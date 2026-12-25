<p align="center">
  <img src="docs/Logo%20PSOrchestra.png" alt="Logo PSOrchestra" width="600">
</p>

# PSOrchestra

Exécuter des scripts PowerShell à la demande via une API REST sécurisée par certificat client (mTLS).

- Les scripts `.ps1` existants deviennent appelables en HTTP, sans réécriture.
- Chaque Worker tourne sous sa propre identité Windows (un pool IIS) : un script n'a que les droits de ce compte.
- Appel synchrone ou asynchrone (mode hybride `?wait=N`).
- PowerShell 7 et Windows PowerShell 5.1.
- Protection contre la surcharge : quota de lancements par client, file d'attente limitée.

Une présentation courte est disponible dans [docs/PSOrchestra.pptx](docs/PSOrchestra.pptx).

## Architecture

```
Client ──HTTPS + certificat──▶ PSOController.API ──HTTP (local)───────▶ PSOWorker (pool IIS « default »)          ──▶ pwsh / powershell
                                                    ├─HTTP (local)───────▶ PSOWorker (pool IIS « messaging »)        ──▶ pwsh / powershell
                                                    └─HTTPS + certificat─▶ PSOWorker distant (autre domaine AD, gMSA) ──▶ pwsh / powershell
                                                                                  │
                                                                                  └─HTTPS + certificat─▶ HashiCorp Vault (secrets, facultatif)
```

| Projet | Rôle |
|---|---|
| `PSOController.API` | Point d'entrée unique. Vérifie le certificat client, route l'appel vers le bon Worker, préfixe les ids de job par le nom du Worker (`messaging-42`). |
| `PSOWorker` | Met le script en file (Hangfire, stockage en mémoire), le lance avec PowerShell et conserve sortie et code retour. Une instance par identité Windows, sur le serveur de l'API ou sur un serveur d'un autre domaine. Peut injecter des secrets Vault dans les scripts. |
| `PSOrchestra.Common` | Code partagé : vérification des certificats clients par empreinte, chargement et contrôle des certificats que l'application présente (clé privée lisible, usage « Authentification du client », validité). |

.NET 9, hébergement IIS (module ASP.NET Core).

## Authentification et secrets

### Trois connexions, trois certificats

Chaque saut est authentifié par un certificat client (TLS mutuel). Le client ne parle jamais directement aux Workers.

```
 Client ──(certificat A)──▶ API ──(certificat B)──▶ Worker ──(certificat C)──▶ Vault
```

| Connexion | Certificat présenté | Vérifié par |
|---|---|---|
| Client → API | **A** : certificat de l'appelant (poste, outil, ordonnanceur) | `ClientCertificate:Thumbprints` de l'**API** |
| API → Worker distant | **B** : certificat de l'API, **le même pour tous les Workers** | `ClientCertificate:Thumbprints` du **Worker** |
| Worker → Vault | **C** : certificat hvault du Worker | Rôle `cert` de Vault (`Vault:Auth:Role`) |

En sens inverse, chaque client vérifie le certificat serveur : l'API celui du Worker (`ServerThumbprint` ou chaîne approuvée), le Worker celui de Vault (`Vault:ServerThumbprint` ou chaîne approuvée).

### Quelle empreinte va où

| Fichier | Clé | Empreinte de… | Rôle |
|---|---|---|---|
| API | `ClientCertificate:Thumbprints` | certificats des clients (A) | Autoriser les appelants |
| API | `WorkerAuth:ClientCertificateThumbprint` | **certificat de l'API (B)** | Présenté à tous les Workers distants |
| API | `Workers:<nom>:ServerThumbprint` | certificat HTTPS du Worker | Épingler l'identité du Worker (facultatif) |
| Worker | `ClientCertificate:Thumbprints` | **certificat de l'API (B)** | N'accepter que l'API |
| Worker | `Vault:Auth:CertificateThumbprint` | certificat hvault (C) | S'authentifier auprès de Vault |
| Worker | `Vault:ServerThumbprint` | certificat HTTPS de Vault | Épinglage (facultatif) |

- Les deux lignes **B** portent la même empreinte. Erreur classique : mettre dans la liste du Worker le certificat d'un client ou le certificat HTTPS d'IIS.
- **Worker local** (même serveur que l'API, appelé en `http://localhost`) : laisser `ClientCertificate:Thumbprints` **vide** dans le Worker. Seuls les appels de la machine elle-même sont acceptés, sans certificat (impossible en HTTP). Dès que la liste contient une empreinte, le certificat est exigé, y compris en local.
- Les certificats B et C doivent être dans `LocalMachine\My`, avec l'usage « Authentification du client » et une **clé privée lisible par le compte du pool IIS**. Sinon l'application refuse de démarrer et indique le compte à autoriser (le certificat C seul ne bloque pas le Worker : seuls les scripts qui attendent un secret échouent).

### Appel API → Worker distant, pas à pas

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant A as API (serveur A)
    participant I as IIS du Worker (serveur B)
    participant W as Worker
    C->>A: POST /scripts/msgp/hello + certificat A
    A->>A: A dans ClientCertificate:Thumbprints de l'API ? sinon 401 / 403
    A->>I: Négociation TLS
    I-->>A: Demande de certificat client (clientcertnegotiation=enable)
    A->>I: Certificat B (clé privée lue par le pool de l'API)
    A->>A: Certificat serveur du Worker = ServerThumbprint ou chaîne approuvée ? sinon 502
    I->>W: Requête + certificat B
    W->>W: B dans ClientCertificate:Thumbprints du Worker ? sinon 401 / 403
    W-->>A: 200 (résultat) ou 202 (id du job)
    A-->>C: Réponse, id préfixé (msgp-42)
```

Ce que voit le client quand le Worker pose problème : **`502`** si le Worker refuse l'API ou si son certificat serveur est refusé, **`503`** s'il est injoignable (ou si sa file est pleine, voir [Protection contre la surcharge](#protection-contre-la-surcharge)). La cause détaillée (proxy, connexion coupée, TLS…) est dans le log de l'API.

### Secrets Vault injectés dans les scripts

```mermaid
sequenceDiagram
    autonumber
    participant W as Worker
    participant V as Vault
    participant S as Script .ps1
    W->>W: Job « Get-MailboxReport » : Scripts:Secrets → [toto]
    alt pas de token valide
        W->>V: POST /v1/auth/cert/login {name: rôle} + certificat C + X-Vault-Namespace
        V-->>W: client_token (réutilisé jusqu'à 80 % de sa durée)
    end
    alt secret absent du cache (5 min)
        W->>V: GET /v1/secret/data/profiles/toto + X-Vault-Token
        V-->>W: data.data = {username, password}
    end
    W->>S: Lancement avec PSO_SECRET_TOTO_USERNAME, PSO_SECRET_TOTO_PASSWORD
    S-->>W: Sortie (valeurs des secrets remplacées par ***)
```

- Les secrets sont lus au moment de l'exécution : jamais dans les arguments des jobs Hangfire, jamais journalisés.
- Seuls les scripts listés dans `Scripts:Secrets` reçoivent des secrets, et seulement ceux prévus pour eux.
- Sans `Vault:Url`, rien n'est appelé : le Worker fonctionne normalement. Si un secret ne peut pas être lu, le job échoue **sans lancer le script**, avec un message explicite.

Configuration détaillée : [Secrets HashiCorp Vault](#secrets-hashicorp-vault-facultatif).

### Diagnostic

| Symptôme | Où le voir | Cause et correction |
|---|---|---|
| `403.7` | IIS du Worker | Certificat client non demandé dès la connexion : binding avec `clientcertnegotiation=enable` (voir [Déploiement IIS](#certificat-client-mtls)) |
| `403.16` | IIS du Worker | Émetteur du certificat B non approuvé : racine dans `LocalMachine\Root` du serveur Worker |
| `401` / `403` | Log du Worker (`refusée : …`) | Empreinte reçue absente de `ClientCertificate:Thumbprints` du Worker, ou Worker local appelé depuis une autre machine |
| `500.30` au démarrage | Log de l'API ou du Worker | Clé privée illisible par le compte du pool : `certlm.msc` → certificat → Toutes les tâches → Gérer les clés privées → **Lecture** pour `IIS AppPool\<pool>` (ou le gMSA) |
| `502` | Réponse de l'API | Le Worker refuse l'API, ou le certificat serveur du Worker est refusé (détail dans le log de l'API) |
| `503` sans `Retry-After` | Réponse de l'API | Connexion impossible ou coupée : cause détaillée dans le log de l'API |
| `503` avec `Retry-After` | Réponse de l'API, log du Worker | File d'attente du Worker pleine : réessayer plus tard, ou augmenter `Workers:MaxQueued` |
| `429` | Réponse et log de l'API | Quota de lancements du certificat dépassé : attendre `Retry-After`, ou augmenter `RateLimit:LaunchesPerMinute` |
| `401` sur `/hangfire` | Navigateur | Normal depuis une autre machine : le tableau de bord n'est accessible que depuis le serveur lui-même |
| Job `Failed` « Vault, … HTTP 400 » | `GET /jobs/{id}` | Login refusé : rôle (`Vault:Auth:Role`) ou certificat C non reconnu par ce rôle |
| Job `Failed` « Vault, … HTTP 403 » | `GET /jobs/{id}` | La policy du rôle n'autorise pas ce chemin |
| Job `Failed` « Secret … introuvable » | `GET /jobs/{id}` | `Mount` ou `Path` incorrect dans `Vault:Secrets` |

## Utilisation

| Méthode | Route | Rôle |
|---|---|---|
| `POST` | `/scripts/{name}` | Lance un script sur le Worker `default` |
| `POST` | `/scripts/{worker}/{name}` | Lance un script sur un Worker précis |
| `GET` | `/jobs/{id}` | État, horaires, code retour et sortie d'un job |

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

Résultat d'un job :

```json
{
  "id": "default-2",
  "state": "Succeeded",
  "startedAt": "2026-12-20T14:03:21.1234567+01:00",
  "finishedAt": "2026-12-20T14:03:22.3580246+01:00",
  "durationMs": 1234,
  "exitCode": 0,
  "output": "{\"nom\":\"Dupont\"}\r\n",
  "result": { "nom": "Dupont" },
  "error": null,
  "worker": "default"
}
```

- **`startedAt`** / **`finishedAt`** : début et fin du processus PowerShell (heure du serveur du Worker, avec son décalage UTC). L'attente en file n'est pas comptée. `null` tant que le script n'a pas démarré ou fini, ou s'il n'a pas pu être lancé.
- **`durationMs`** : durée d'exécution en millisecondes, démarrage de PowerShell compris.
- **`output`** : sortie brute du script, toujours du texte.
- **`result`** : la même sortie décodée, si elle est entièrement un objet ou un tableau JSON valide. Toujours présent, `null` sinon (texte, nombre seul, JSON mélangé à des avertissements ou à des lignes `[ERR]`, plus de 60 niveaux d'imbrication). Dans le script, terminer par `... | ConvertTo-Json -Depth 10 -Compress` et n'écrire rien d'autre.

Exemple :

```powershell
Invoke-RestMethod "https://psorchestra/scripts/hello?wait=30" -Method Post `
  -CertificateThumbprint D5B3D05BF551D0E4E5F74E74BBF0171D01A8CE3F `
  -ContentType application/json -Body '{"Parameters":{"Nom":"Dupont"}}'
```

### Protection contre la surcharge

| Protection | Défaut | Réglage | Dépassement |
|---|---|---|---|
| Lancements par minute et par certificat client | 60 | API, `RateLimit:LaunchesPerMinute` | `429` |
| Jobs en attente par Worker (deux files confondues, hors scripts en cours) | 100 | Worker, `Workers:MaxQueued` | `503` |
| Scripts simultanés par Worker | 9 | Worker, `Workers:Reserved` + `Workers:General` | mise en file |

- Les réponses `429` et `503` (file pleine) portent l'en-tête **`Retry-After`** : délai conseillé avant de réessayer, en secondes. Le script n'a pas été lancé, l'appel peut être renvoyé sans risque de double exécution.
- Le quota porte sur une minute glissante et compte tous les `POST /scripts/…` du certificat, tous Workers confondus, y compris ceux qui échouent (script inconnu…). `GET /jobs/{id}` n'est pas limité.
- Deux outils qui partagent un certificat partagent le même quota.
- Les compteurs sont en mémoire : ils repartent à zéro au recyclage du pool de l'API.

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
- **`RateLimit:LaunchesPerMinute`** : lancements autorisés par minute et par certificat client (`60` si la clé est absente, `0` pour désactiver).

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

Erreurs renvoyées au client quand un Worker distant pose problème : `502` si son certificat serveur est refusé ou s'il refuse le certificat de l'API, `503` s'il est injoignable. Le log de l'API donne la cause détaillée (voir [Diagnostic](#diagnostic)).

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
| `Workers:MaxQueued` | `100` | Jobs en attente au maximum ; au-delà, `503` avec `Retry-After` (`0` : pas de limite) |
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
| `Scripts:Secrets:*` | | Noms logiques des secrets injectés dans **tous** les scripts (en plus de ceux du script) |

Chaque clé du secret devient une variable `PSO_SECRET_<NOM>_<CLE>` (en majuscules, caractères hors `A-Z0-9` remplacés par `_`). Avec l'exemple ci-dessus, si le secret `secret/data/profiles/toto` contient `username` et `password` :

```powershell
$cred = [pscredential]::new($env:PSO_SECRET_TOTO_USERNAME,
        (ConvertTo-SecureString $env:PSO_SECRET_TOTO_PASSWORD -AsPlainText -Force))
```

Seul le préfixe `PSO_SECRET_` est imposé par le Worker. `<NOM>` est le nom logique choisi dans `Vault:Secrets`, `<CLE>` le nom de la clé dans Vault : les deux sont libres. Préférer des clés en minuscules séparées par `_`, sans préfixe redondant (`restheart_ro_username` plutôt que `pso_restheart_ro_username`).

Exemple : un secret commun à tous les scripts, plus un secret réservé à l'un d'eux :

```json
"Scripts": { "Secrets": { "*": [ "prod" ], "id_check": [ "exchange" ] } },
"Vault": {
  "Secrets": {
    "prod":     { "Path": "dotnet-profiles/psorchestra/prod" },
    "exchange": { "Path": "dotnet-profiles/psorchestra/exchange" }
  }
}
```

Tous les scripts reçoivent `PSO_SECRET_PROD_*` (par exemple `$env:PSO_SECRET_PROD_RESTHEART_RO_USERNAME`) ; `id_check` reçoit en plus `PSO_SECRET_EXCHANGE_*`. Une nouvelle clé ajoutée dans Vault sous un chemin déjà déclaré arrive dans les scripts sans modifier `appsettings.json`, au plus tard après `Vault:CacheMinutes`.

- Seuls les scripts listés dans `Scripts:Secrets` reçoivent des secrets, et uniquement ceux déclarés pour eux. La clé `"*"` déclare des secrets communs à tous les scripts : `"Secrets": { "*": [ "commun" ] }`.
- Les secrets sont lus au moment de l'exécution : ils ne figurent jamais dans les arguments des jobs Hangfire. Leurs valeurs (4 caractères ou plus) sont remplacées par `***` dans la sortie conservée, et ne sont jamais journalisées.
- Si un secret ne peut pas être lu (Vault absent ou injoignable, certificat inutilisable, secret inconnu), le job échoue **sans lancer le script**, avec un message explicite. Au démarrage, le Worker journalise l'état de Vault et les incohérences de configuration, sans jamais refuser de démarrer.

## Sécurité

- **Authentification mTLS à chaque saut** : client → API, API → Worker distant, Worker → Vault (voir [Authentification et secrets](#authentification-et-secrets)). Sans certificat : `401`. Empreinte inconnue ou certificat expiré : `403`.
- **Secrets** : lus dans Vault au moment de l'exécution, transmis au seul processus du script, masqués dans la sortie, jamais journalisés ni stockés dans les jobs.
- **Moindre privilège** : chaque Worker s'exécute sous l'identité de son pool IIS.
- **Entrées contrôlées** : seuls les scripts présents dans `Scripts:Path` sont exécutables ; noms de scripts et de paramètres filtrés ; les arguments sont passés sans interprétation par un shell.
- **Exécution maîtrisée** : timeout par script, pas de relance automatique ; lancements par client, file d'attente et exécutions simultanées plafonnés (voir [Protection contre la surcharge](#protection-contre-la-surcharge)).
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
2. Binding HTTPS uniquement (pas de binding HTTP), sur le port choisi (443, 4431…), avec la commande `netsh ... clientcertnegotiation=enable verifyclientcertrevocation=disable` **sur ce port** (`hostnameport=<hôte>:4431` ou `ipport=0.0.0.0:4431`). Paramètres SSL du site : certificats clients « Exiger ».
3. Partie publique du certificat client de l'API (B) dans `Cert:\LocalMachine\Root` du serveur Worker s'il est autosigné. Son empreinte va dans `ClientCertificate:Thumbprints` du Worker (web.config : `ClientCertificate__Thumbprints__0`).
4. Pare-feu : n'autoriser ce port que depuis le serveur de l'API.
5. Côté API : déclarer le Worker (`Url` avec le port, `ServerThumbprint`) et, une seule fois, le certificat client (`WorkerAuth:ClientCertificateThumbprint`) dans `LocalMachine\My`. Donner à l'identité du pool de l'API la **lecture de la clé privée** : `certlm.msc` → certificat → Toutes les tâches → Gérer les clés privées → Ajouter → Emplacements : **le serveur local** → `IIS AppPool\<pool de l'API>` (ou le gMSA) → Lecture. Sans ce droit, l'API refuse de démarrer (500.30) et le log nomme le compte.

Vérification depuis le serveur de l'API, en administrateur (même client HTTP .NET que l'API) :

```powershell
Invoke-RestMethod https://<worker>:<port>/<chemin>/ -Certificate (Get-Item Cert:\LocalMachine\My\<empreinte B>)   # Hello World!
```

Secrets Vault : importer le certificat client Vault (C) dans `LocalMachine\My` du serveur Worker (clé non exportable, usage « Authentification du client »), donner à l'identité du pool du Worker la lecture de sa clé privée (même procédure), et limiter la policy du rôle cert à la lecture des chemins de ce Worker.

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

Le tableau de bord Hangfire de chaque Worker est sur `/hangfire`, accessible depuis le serveur lui-même uniquement (par exemple `https://localhost/psoworker/hangfire` sur le serveur du Worker) ; depuis une autre machine il répond `401`.

## Limites et pistes

- Stockage Hangfire en mémoire : les jobs et leurs résultats sont perdus au recyclage du pool.
- Taille de la sortie d'un script non limitée : elle est gardée entièrement en mémoire.
- Paramètres de scripts en chaînes uniquement (voir [Utilisation](#utilisation)).
- Pas d'autorisation fine : tout certificat client accepté par l'API peut lancer n'importe quel script sur n'importe quel Worker.
- Un seul certificat client (B) pour tous les Workers distants.
- Chaque exécution démarre un nouveau processus PowerShell : les modules lourds (Exchange…) sont rechargés à chaque fois.
