# PSOrchestra

Exécuter des scripts PowerShell à la demande via une API REST sécurisée par certificat client (mTLS).

- Les scripts `.ps1` existants deviennent appelables en HTTP, sans réécriture.
- Chaque Worker tourne sous sa propre identité Windows (un pool IIS) : un script n'a que les droits de ce compte.
- Appel synchrone ou asynchrone (mode hybride `?wait=N`).
- PowerShell 7 et Windows PowerShell 5.1.

Une présentation courte est disponible dans [docs/PSOrchestra.pptx](docs/PSOrchestra.pptx).

## Architecture

```
Client ──HTTPS + certificat──▶ PSOController.API ──HTTP (local)───────▶ PSOWorker (pool IIS « default »)          ──▶ pwsh / powershell
                                                    ├─HTTP (local)───────▶ PSOWorker (pool IIS « messaging »)        ──▶ pwsh / powershell
                                                    └─HTTPS + certificat─▶ PSOWorker distant (autre domaine AD, gMSA) ──▶ pwsh / powershell
```

| Projet | Rôle |
|---|---|
| `PSOController.API` | Point d'entrée unique. Vérifie le certificat client, route l'appel vers le bon Worker, préfixe les ids de job par le nom du Worker (`messaging-42`). |
| `PSOWorker` | Met le script en file (Hangfire, stockage en mémoire), le lance avec PowerShell et conserve sortie et code retour. Une instance par identité Windows, sur le serveur de l'API ou sur un serveur d'un autre domaine. |
| `PSOrchestra.Common` | Code partagé : vérification des certificats clients par empreinte. |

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

#### Workers distants (mTLS API → Worker)

```json
{
  "Workers": {
    "default": "http://localhost:5080/",
    "corp": { "Url": "https://wrk01.corp.local/", "ServerThumbprint": "A1B2C3..." },
    "dmz":  { "Url": "https://wrk01.dmz.local/" }
  },
  "WorkerAuth": {
    "ClientCertificateThumbprint": "D4E5F6..."
  }
}
```

- **`Url`** : adresse HTTPS du Worker distant. Un Worker peut toujours être déclaré par une simple chaîne.
- **`ServerThumbprint`** (facultatif) : empreinte attendue du certificat serveur du Worker (épinglage). Seul ce certificat est accepté, sans vérifier la chaîne : adapté à un certificat autosigné ou émis par l'AC d'un autre domaine. Sans cette clé, le certificat du Worker doit être approuvé par le serveur de l'API (chaîne, nom d'hôte, dates). Les Workers d'un même `hôte:port` partagent la même empreinte.
- **`WorkerAuth:ClientCertificateThumbprint`** : certificat que l'API présente aux Workers, cherché dans `LocalMachine\My` puis `CurrentUser\My`. Il doit avoir une clé privée lisible par l'identité du pool de l'API et l'usage « Authentification du client ». Sinon, l'API refuse de démarrer. Vide : aucun certificat présenté (Workers locaux en HTTP).

Erreurs renvoyées au client quand un Worker distant pose problème : `502` si son certificat serveur est refusé ou s'il refuse le certificat de l'API (détails dans le log de l'API), `503` s'il est injoignable.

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
| `ClientCertificate:Thumbprints` | vide | Empreinte(s) du certificat client de l'API. Vide : seuls les appels depuis la machine elle-même sont acceptés (Worker local). Renseigné : certificat obligatoire, y compris en local (`401` sans certificat, `403` si inconnu ou expiré). `/hangfire` n'est pas concerné. |

Toute clé peut aussi être fournie en variable d'environnement, par exemple dans le `web.config` (`Scripts__DefaultVersion`, `ClientCertificate__Thumbprints__0`…).

#### Secrets HashiCorp Vault (facultatif)

Un Worker peut lire des secrets dans Vault (moteur KV) et les transmettre aux scripts en **variables d'environnement**. Sans `Vault:Url`, Vault est désactivé : le Worker démarre et exécute normalement les scripts qui n'ont pas besoin de secret.

```json
"Scripts": {
  "Secrets": {
    "Get-MailboxReport": [ "toto" ]
  }
},
"Vault": {
  "Url": "https://hvault.domaine.local",
  "Namespace": "MON/NAMESPACE",
  "Auth": { "Mount": "cert", "Role": "mon-role", "CertificateThumbprint": "AB12..." },
  "Secrets": {
    "toto": { "Mount": "secret", "Path": "profiles/toto" }
  }
}
```

| Clé | Défaut | Rôle |
|---|---|---|
| `Vault:Url` | vide | Adresse du Vault (un `/v1` final est toléré). Vide : Vault désactivé |
| `Vault:Namespace` | vide | Namespace Vault Enterprise (en-tête `X-Vault-Namespace`) |
| `Vault:ServerThumbprint` | vide | Empreinte épinglée du certificat serveur du Vault. Vide : le certificat doit être approuvé par le serveur du Worker |
| `Vault:Auth:Mount` | `cert` | Méthode d'authentification par certificat (`/v1/auth/{Mount}/login`) |
| `Vault:Auth:Role` | vide | Rôle cert (champ `name` du login) |
| `Vault:Auth:CertificateThumbprint` | vide | Certificat client, cherché dans `LocalMachine\My` puis `CurrentUser\My` |
| `Vault:CacheMinutes` | `5` | Durée de conservation en mémoire d'un secret lu (`0` : relu à chaque exécution) |
| `Vault:TimeoutSeconds` | `30` | Délai maximal d'un appel au Vault |
| `Vault:Secrets:<nom>` | | Nom logique → `Mount` (défaut `secret`), `Path`, `KvVersion` (défaut `2`) |
| `Scripts:Secrets:<script>` | | Noms logiques des secrets injectés dans ce script (nom sans `.ps1`) |

Chaque clé du secret devient une variable `PSO_SECRET_<NOM>_<CLE>` (en majuscules, caractères hors `A-Z0-9` remplacés par `_`). Avec l'exemple ci-dessus, si le secret `secret/data/profiles/toto` contient `username` et `password` :

```powershell
$cred = [pscredential]::new($env:PSO_SECRET_TOTO_USERNAME,
        (ConvertTo-SecureString $env:PSO_SECRET_TOTO_PASSWORD -AsPlainText -Force))
```

- Seuls les scripts listés dans `Scripts:Secrets` reçoivent des secrets, et uniquement ceux déclarés pour eux.
- Les secrets sont lus au moment de l'exécution : ils ne figurent jamais dans les arguments des jobs Hangfire. Leurs valeurs (4 caractères ou plus) sont remplacées par `***` dans la sortie conservée, et ne sont jamais journalisées.
- Si un secret ne peut pas être lu (Vault absent ou injoignable, certificat inutilisable, secret inconnu), le job échoue **sans lancer le script**, avec un message explicite. Au démarrage, le Worker journalise l'état de Vault et les incohérences de configuration, sans jamais refuser de démarrer.

## Sécurité

- **Authentification mTLS** : le client présente un certificat dont l'empreinte figure dans `ClientCertificate:Thumbprints`. Sans certificat : `401`. Empreinte inconnue ou certificat expiré : `403`.
- **Moindre privilège** : chaque Worker s'exécute sous l'identité de son pool IIS.
- **Entrées contrôlées** : seuls les scripts présents dans `Scripts:Path` sont exécutables ; noms de scripts et de paramètres filtrés ; les arguments sont passés sans interprétation par un shell.
- **Exécution maîtrisée** : timeout par script, pas de relance automatique, nombre d'exécutions simultanées plafonné.
- **API → Worker** : un Worker local (même serveur, HTTP, sans empreinte configurée) n'accepte que les appels de la machine elle-même. Un Worker distant exige le certificat client de l'API (mTLS), et l'API vérifie le certificat serveur du Worker (épinglage ou chaîne approuvée).
- **Limite connue** : tout certificat client accepté par l'API peut lancer n'importe quel script sur n'importe quel Worker.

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

#### Worker distant (autre domaine AD)

1. Pool IIS sous un compte du domaine cible (de préférence un gMSA).
2. Binding HTTPS uniquement (pas de binding HTTP), avec la même commande `netsh ... clientcertnegotiation=enable verifyclientcertrevocation=disable` que pour l'API.
3. Partie publique du certificat client de l'API dans `Cert:\LocalMachine\Root` du serveur Worker s'il est autosigné. Son empreinte va dans `ClientCertificate:Thumbprints` du Worker (web.config : `ClientCertificate__Thumbprints__0`).
4. Pare-feu : n'autoriser le port 443 que depuis le serveur de l'API.
5. Côté API : déclarer le Worker (`Url`, `ServerThumbprint`) et, une seule fois, le certificat client (`WorkerAuth:ClientCertificateThumbprint`) dans `LocalMachine\My`. Donner à l'identité du pool de l'API la lecture de la clé privée (`certlm.msc` → certificat → Toutes les tâches → Gérer les clés privées).

Secrets Vault : importer le certificat client Vault dans `LocalMachine\My` (clé non exportable, usage « Authentification du client »), donner à l'identité du pool du Worker la lecture de sa clé privée, et limiter la policy du rôle cert à la lecture des chemins de ce Worker.

Renouvellement sans coupure : ajouter la nouvelle empreinte dans `ClientCertificate:Thumbprints` des Workers, basculer `WorkerAuth:ClientCertificateThumbprint` sur l'API, puis retirer l'ancienne empreinte. L'API journalise un avertissement à son démarrage quand son certificat expire dans moins de 30 jours.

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
