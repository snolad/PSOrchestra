# PSOrchestra

Exécuter des scripts PowerShell à la demande via une API REST sécurisée par certificat client (mTLS).

- Les scripts `.ps1` existants deviennent appelables en HTTP, sans réécriture.
- Chaque Worker tourne sous sa propre identité Windows (un pool IIS) : un script n'a que les droits de ce compte.
- Appel synchrone ou asynchrone (mode hybride `?wait=N`).
- PowerShell 7 et Windows PowerShell 5.1.

Une présentation courte est disponible dans [docs/PSOrchestra.pptx](docs/PSOrchestra.pptx).

## Architecture

```
Client ──HTTPS + certificat──▶ PSOController.API ──HTTP──▶ PSOWorker (pool IIS « default »)    ──▶ pwsh / powershell
                                                    └────▶ PSOWorker (pool IIS « messaging ») ──▶ pwsh / powershell
```

| Projet | Rôle |
|---|---|
| `PSOController.API` | Point d'entrée unique. Vérifie le certificat client, route l'appel vers le bon Worker, préfixe les ids de job par le nom du Worker (`messaging-42`). |
| `PSOWorker` | Met le script en file (Hangfire, stockage en mémoire), le lance avec PowerShell et conserve sortie et code retour. Une instance par identité Windows. |

.NET 9, hébergement IIS (module ASP.NET Core).

## Utilisation

| Méthode | Route | Rôle |
|---|---|---|
| `POST` | `/scripts/{name}` | Lance un script sur le Worker `default` |
| `POST` | `/scripts/{worker}/{name}` | Lance un script sur un Worker précis |
| `GET` | `/jobs/{id}` | État, code retour et sortie d'un job |

`{name}` est le nom du script sans `.ps1`. Documentation interactive : `/swagger`.

Corps facultatif :

```json
{
  "Version": "5.1",
  "Parameters": { "Nom": "Dupont", "Count": "5" }
}
```

- **`Version`** : `"7"` ou `"5.1"`. Par défaut, `Scripts:DefaultVersion` du Worker.
- **`Parameters`** : transmis au script sous la forme `-Nom valeur`. Les valeurs sont des **chaînes** ; PowerShell les convertit vers le type déclaré dans le `param()` du script (`[int]`, `[datetime]`…). Non pris en charge : `[switch]`, `[bool]` (peu fiable), tableaux et objets.

Réponses :

- **Sans `wait`** : `202` immédiat avec l'id du job, à suivre avec `GET /jobs/{id}`.
- **Avec `?wait=N`** (60 s max) : le job passe en file prioritaire ; `200` avec le résultat s'il finit à temps, sinon `202` avec l'id.

Exemple :

```powershell
Invoke-RestMethod "https://psorchestra/scripts/hello?wait=30" -Method Post `
  -CertificateThumbprint D5B3D05BF551D0E4E5F74E74BBF0171D01A8CE3F `
  -ContentType application/json -Body '{"Parameters":{"Nom":"Dupont"}}'
```

## Configuration

### API (`PSOController.API/appsettings.json`)

```json
{
  "Workers": {
    "default": "http://localhost:5080/",
    "messaging": "http://localhost:5080/messaging/"
  },
  "ClientCertificate": {
    "Thumbprints": [ "D5B3D05BF551D0E4E5F74E74BBF0171D01A8CE3F" ]
  }
}
```

- **`Workers`** : nom → URL de chaque Worker. Le Worker `default` est utilisé par `POST /scripts/{name}`.
- **`ClientCertificate:Thumbprints`** : empreintes des certificats clients autorisés. Espaces, `:` et caractères invisibles copiés depuis `certmgr.msc` sont tolérés. **Liste vide = l'API refuse de démarrer.**

### Worker (`PSOWorker/appsettings.json`)

| Clé | Défaut | Rôle |
|---|---|---|
| `Scripts:Path` | `..\PSOScripts` | Dossier des scripts autorisés |
| `Scripts:DefaultVersion` | `7` | `"7"` ou `"5.1"` |
| `Scripts:Pwsh7` / `Scripts:Pwsh51` | chemins standards | Exécutables PowerShell |
| `Scripts:TimeoutMinutes` | `60` | Durée max d'un script, au-delà il est arrêté |
| `Workers:Reserved` | `3` | Exécutions réservées aux appels `?wait` |
| `Workers:General` | `6` | Exécutions générales (`?wait` en priorité, puis le reste) |
| `Workers:MaxWaitSeconds` | `60` | Valeur max de `wait` |

Toute clé peut aussi être fournie en variable d'environnement, par exemple dans le `web.config` (`Scripts__DefaultVersion`, `ClientCertificate__Thumbprints__0`…).

## Sécurité

- **Authentification mTLS** : le client présente un certificat dont l'empreinte figure dans `ClientCertificate:Thumbprints`. Sans certificat : `401`. Empreinte inconnue ou certificat expiré : `403`.
- **Moindre privilège** : chaque Worker s'exécute sous l'identité de son pool IIS.
- **Entrées contrôlées** : seuls les scripts présents dans `Scripts:Path` sont exécutables ; noms de scripts et de paramètres filtrés ; les arguments sont passés sans interprétation par un shell.
- **Exécution maîtrisée** : timeout par script, pas de relance automatique, nombre d'exécutions simultanées plafonné.
- **Limite connue** : l'appel API → Worker est en HTTP sans authentification. Les Workers ne doivent être joignables qu'en local depuis l'API.

## Déploiement IIS

### Certificat client (mTLS)

Avec « Exiger les certificats clients » seul, IIS demande le certificat par renégociation, interdite en TLS 1.3 et HTTP/2 : Edge n'affiche pas le choix du certificat et Swagger affiche « Failed to load API definition ». Il faut demander le certificat dès la connexion TLS (PowerShell administrateur) :

```powershell
netsh http show sslcert hostnameport=psorchestra:443   # noter Certificate Hash et Application ID
netsh http delete sslcert hostnameport=psorchestra:443
netsh http add sslcert hostnameport=psorchestra:443 certhash=<Certificate Hash> appid="{<Application ID>}" certstorename=MY clientcertnegotiation=enable verifyclientcertrevocation=disable
iisreset
```

- `verifyclientcertrevocation=disable` est nécessaire pour un certificat autosigné (pas de liste de révocation) ; c'est la liste d'empreintes de l'API qui fait foi.
- Modifier le binding HTTPS depuis le gestionnaire IIS peut remettre ces options à `Disabled` : revérifier avec `netsh http show sslcert`.

Côté serveur, la partie publique (`.cer`) d'un certificat client autosigné doit être dans `Cert:\LocalMachine\Root`.

Côté client, le certificat doit être dans `Cert:\CurrentUser\My`, avec sa clé privée et l'usage « Authentification du client ». Pour en créer un :

```powershell
New-SelfSignedCertificate -Subject "CN=PSOrchestra Client" -CertStoreLocation Cert:\CurrentUser\My `
  -KeyUsage DigitalSignature -TextExtension @("2.5.29.37={text}1.3.6.1.5.5.7.3.2") -NotAfter (Get-Date).AddYears(3)
```

### Workers

Un Worker = une application IIS avec son propre pool, donc sa propre identité Windows. Le `web.config` du Worker (`inheritInChildApplications="false"`) permet de publier des Workers en sous-applications (ex. `/messaging/`) sans erreur 500.19.

### Logs

Serilog écrit dans `logs\` du dossier de chaque application : `api-AAAAMMJJ.log` et `worker-AAAAMMJJ.log`, un fichier par jour, 30 jours conservés. Une ligne par requête HTTP, plus les événements utiles (certificat refusé, script lancé, échecs) et les erreurs de démarrage. Niveaux réglables dans la section `Serilog` des `appsettings.json`.

L'identité de chaque pool doit pouvoir écrire dans son dossier `logs` :

```powershell
icacls "C:\chemin\PSOWorker\logs" /grant "IIS AppPool\NomDuPool:(OI)(CI)M"
```

## Développement local

```powershell
dotnet run --project PSOWorker --launch-profile http          # http://localhost:5090
dotnet run --project PSOController.API --launch-profile https  # https://localhost:7123, Worker attendu sur 5090
```

L'authentification par certificat s'applique aussi en local : utiliser le profil `https` et déclarer l'empreinte du certificat client dans `ClientCertificate:Thumbprints`. En HTTP, tous les appels reçoivent `401`.

Le tableau de bord Hangfire de chaque Worker est sur `/hangfire` (accessible depuis le serveur lui-même uniquement).

## Limites et pistes

- Stockage Hangfire en mémoire : les jobs et leurs résultats sont perdus au recyclage du pool.
- Paramètres de scripts en chaînes uniquement (voir [Utilisation](#utilisation)).
- Pas d'authentification entre l'API et les Workers.
