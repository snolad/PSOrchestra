# Module_Generator

`Module_Generator.ps1` génère un module PowerShell à partir du Swagger d'une API : chaque route devient une fonction, avec ses paramètres et son aide.

```
https://adtech.corp/swagger/index.html  ──▶  Module_Generator.ps1  ──▶  module ADTech  ──▶  Get-ADTechUsers, Get-ADTechGroups…
```

Le générateur lit seulement le document Swagger. Il n'appelle aucune route de l'API.

Deux authentifications sont prises en charge, séparément ou ensemble : le certificat client (mTLS) et [OAuth2](#api-protégée-par-oauth2) (bearer token).

> `Module_Generator.ps1` remplace `Module_Generator_v1.ps1`, conservé dans ce dossier : mêmes paramètres, avec OAuth2 en plus.

Les exemples utilisent l'API ADTech (`https://adtech.corp`). Les noms, DN et GUID sont fictifs.

## Prérequis

- Windows PowerShell 5.1 ou PowerShell 7.
- Un accès réseau à l'API.
- Si l'API utilise OAuth2 : l'URL du serveur de jetons, un identifiant client et son secret.
- Si l'API exige un certificat client : ce certificat dans `Cert:\CurrentUser\My` ou `Cert:\LocalMachine\My`, avec sa clé privée et l'usage « Authentification du client ».

## Démarrage rapide

Depuis le dossier qui contient le script :

```powershell
# 1. Générer le module (le dossier de sortie doit exister)
New-Item -ItemType Directory -Force C:\Temp\Modules | Out-Null

.\Module_Generator.ps1 -Uri https://adtech.corp/swagger/index.html `
  -ModuleName ADTech `
  -CertificateSubject psorchestra-client `
  -OutputPath C:\Temp\Modules

# 2. Charger le module et se connecter
Import-Module C:\Temp\Modules\ADTech -Force
Connect-ADTech

# 3. Utiliser l'API
Get-ADTechOperation                                  # liste des fonctions
Get-ADTechUsersBySamAccountName -SamAccountName jdupont
```

Remplacer `psorchestra-client` par le nom (CN) ou le nom convivial de votre certificat. `Connect-ADTech` reprend l'URL et le certificat donnés à la génération.

Si le script est bloqué par la stratégie d'exécution, l'autoriser pour la session en cours :

```powershell
Set-ExecutionPolicy -Scope Process Bypass
```

## API protégée par OAuth2

Donner les paramètres OAuth2 à la génération, puis le secret à la connexion. Exemple avec une API CRM fictive :

```powershell
.\Module_Generator.ps1 -Uri https://crm.corp/swagger/index.html -ModuleName CRM -OutputPath C:\Temp\Modules `
  -OAuth2 `
  -TokenUrl https://sso.corp/realms/prod/protocol/openid-connect/token `
  -ClientId crm-batch `
  -Scope crm.read, crm.write

Import-Module C:\Temp\Modules\CRM -Force
Connect-CRM -ClientSecret (Read-Host 'Secret' -AsSecureString)
```

`-TokenUrl` est facultatif si le document Swagger déclare l'URL du serveur de jetons. Les scopes, eux, ne sont jamais choisis automatiquement : le générateur affiche ceux du document.

Le jeton est demandé dès `Connect-CRM`, puis renouvelé avant son expiration ou après une réponse `401`.

> **Secrets :** ni le secret ni le jeton ne sont écrits dans le module. Il faut redonner le secret à chaque nouvelle session. En revanche, `-TokenParameters` est enregistré en clair : ne pas y mettre de secret.

### Dans un script, sans saisie

```powershell
Connect-CRM -ClientSecret (ConvertTo-SecureString $env:CRM_SECRET -AsPlainText -Force)
```

### URL selon le serveur de jetons

| Serveur | `-TokenUrl` | Souvent nécessaire |
|---|---|---|
| Keycloak | `https://<hôte>/realms/<realm>/protocol/openid-connect/token` | |
| ADFS | `https://<hôte>/adfs/oauth2/token` | `-TokenParameters @{ resource = '<identifiant de l''API>' }` |
| Entra ID | `https://login.microsoftonline.com/<tenant>/oauth2/v2.0/token` | `-Scope '<URI de l''API>/.default'` |

### Autres cas

```powershell
# Utilisateur et mot de passe (octroi password)
Connect-CRM -GrantType password -Credential (Get-Credential) -ClientSecret $secret

# Certificat client à la place du secret, pour obtenir le jeton
Connect-CRM -ClientAuthentication Certificate -CertificateSubject crm-client

# Jeton déjà obtenu par ailleurs (non renouvelé)
Connect-CRM -AccessToken (ConvertTo-SecureString $jeton -AsPlainText -Force)
```

La connexion interactive par navigateur (`authorization_code`, `device_code`) n'est pas prise en charge : obtenir le jeton autrement et utiliser `-AccessToken`.

Si le document Swagger est lui-même protégé, ajouter `-ClientSecret` (avec `-TokenUrl` et `-ClientId`) ou `-AccessToken` à la commande de génération.

## Trouver la bonne fonction

```powershell
Get-ADTechOperation *group*                          # filtre sur le nom, la route ou le résumé
Get-Help Get-ADTechUsersBySamAccountName -Full       # paramètres et description
```

Principales fonctions générées pour ADTech (30 au total) :

| Fonction | Route | Rôle |
|---|---|---|
| `Get-ADTechUsers` | `GET /users` | Rechercher par SamAccountName ou UPN |
| `Get-ADTechUsersBySamAccountName` | `GET /users/{samAccountName}` | Lire un utilisateur |
| `Get-ADTechUsersByGuid` | `GET /users/{guid}` | Lire un utilisateur par GUID |
| `Get-ADTechUsersGroups` | `GET /users/{guid}/groups` | Groupes d'un utilisateur |
| `Update-ADTechUsers` | `PATCH /users/{guid}` | Modifier des attributs |
| `Disable-ADTechUsers` / `Enable-ADTechUsers` | `POST /users/{guid}/disable` ou `/enable` | Désactiver ou activer un compte |
| `Move-ADTechUsers` | `POST /users/{guid}/move` | Déplacer vers une autre OU |
| `Get-ADTechGroups` | `GET /groups` | Rechercher un groupe |
| `Get-ADTechGroupsMembers` | `GET /groups/{name}/members` | Membres d'un groupe |
| `Add-ADTechGroups` / `Remove-ADTechGroups` | `POST /groups/add` ou `/remove` | Ajouter ou retirer un membre |

Les routes commencent toutes par `/api/v1.0`.

## Exemples

### Lire

```powershell
Get-ADTechUsers -Upn jdupont@adtech.corp
Get-ADTechUsersAttributes -Guid 11111111-2222-3333-4444-555555555555 -Attribute department
Get-ADTechGroupsMembers -Name GRP-Compta
```

### Modifier

> **Attention :** ces fonctions modifient l'annuaire. Seules les suppressions par `DELETE` (`Remove-ADTechUsers`) demandent une confirmation par défaut. Les autres s'exécutent tout de suite.

Ajouter `-WhatIf` pour simuler sans rien envoyer, ou `-Confirm` pour demander une confirmation. `-WhatIf` affiche la route, mais pas les valeurs transmises.

```powershell
$guid = '11111111-2222-3333-4444-555555555555'

# Simulation, puis exécution
Disable-ADTechUsers -Guid $guid -WhatIf
Disable-ADTechUsers -Guid $guid

# Ajouter un utilisateur à un groupe
Add-ADTechGroups -GroupDN 'CN=GRP-Compta,OU=Groupes,DC=adtech,DC=corp' `
                 -UserDN  'CN=Jean Dupont,OU=Users,DC=adtech,DC=corp'

# Modifier un attribut : le corps est une liste
Update-ADTechUsers -Guid $guid -Body @(
    @{ name = 'department'; value = 'Finance' }
)
```

### Routes dont le corps est une simple chaîne

`Move-`, `Rename-`, `Add-ADTechUsersGroups`, `Remove-ADTechUsersGroups` et `Set-ADTechUsersPassword` attendent une chaîne JSON. Le module envoie telle quelle une chaîne passée à `-Body` : il faut donc la convertir avec `ConvertTo-Json`, qui ajoute les guillemets.

```powershell
Move-ADTechUsers -Guid $guid -Body (ConvertTo-Json 'OU=Archives,DC=adtech,DC=corp')
```

### Appeler une route librement

```powershell
Invoke-ADTechApi GET /api/v1.0/dc
```

### Voir la dernière réponse

```powershell
(Get-ADTechLastResponse).StatusCode
Get-ADTechLastResponse | Format-List      # code, URL, en-têtes et contenu, y compris après une erreur
```

## Choisir des noms plus courts

Les noms sont déduits des routes. `-OperationNames` permet d'en imposer d'autres ; la clé est la méthode suivie de la route exacte :

```powershell
.\Module_Generator.ps1 -Uri https://adtech.corp/swagger/index.html `
  -ModuleName ADTech -CertificateSubject psorchestra-client -OutputPath C:\Temp\Modules -Force `
  -OperationNames @{
    'GET /api/v1.0/users/{samAccountName}'  = 'Get-ADTechUser'
    'GET /api/v1.0/users'                   = 'Find-ADTechUser'
    'POST /api/v1.0/users/{guid}/disable'   = 'Disable-ADTechUser'
  }
```

## Quand l'API change

Relancer la même commande avec `-Force`, puis `Import-Module … -Force`. Ne pas modifier le module à la main : la génération suivante écrase les changements.

## Paramètres du générateur

| Paramètre | Défaut | Rôle |
|---|---|---|
| `-Uri` | | URL de la page Swagger ou du document JSON |
| `-Path` | | Document JSON déjà téléchargé, à la place de `-Uri` |
| `-ModuleName` | Premier élément du nom d'hôte (`Adtech`), ou nom du fichier | Nom du module |
| `-Prefix` | Nom du module | Préfixe des fonctions (`Get-<Prefix>Users`) |
| `-OutputPath` | Dossier courant | Dossier existant où créer le module |
| `-BaseUri` | Déduite du document | URL des appels. À préciser avec `-Path` si le document ne la contient pas |
| `-CertificateSubject` | | Certificat client, par CN, sujet complet ou nom convivial |
| `-CertificateThumbprint` | | Certificat client, par empreinte |
| `-Certificate` | | Certificat client, sous forme d'objet avec clé privée |
| `-OAuth2` | | L'API attend un bearer token. Implicite avec tout autre paramètre OAuth2 |
| `-TokenUrl` | Lue dans le document | URL du serveur de jetons |
| `-GrantType` | Lu dans le document, sinon `client_credentials` | `client_credentials` ou `password` |
| `-ClientId` | | Identifiant client enregistré dans le module |
| `-Scope` | | Scopes demandés |
| `-ClientAuthentication` | `Basic` | `Basic` (secret en en-tête), `Body` (secret dans le corps) ou `Certificate` (sans secret) |
| `-TokenParameters` | | Champs supplémentaires de la demande de jeton (`audience`, `resource`…) |
| `-ClientSecret`, `-AccessToken` | | Pour télécharger un document protégé. Non enregistrés |
| `-OperationNames` | | Noms de fonctions imposés |
| `-ModuleVersion` | `1.0.0` | Version du module |
| `-SkipCertificateCheck` | | Ne vérifie pas le certificat du serveur pendant la génération (labo uniquement) |
| `-Force` | | Remplace un module déjà généré |

Formats acceptés : OpenAPI 3.x et Swagger 2.0, en JSON (pas en YAML).

## Options de connexion

```powershell
Connect-ADTech -CertificateThumbprint <empreinte>    # autre certificat
Connect-ADTech -NoCertificate                        # API sans certificat client
Connect-ADTech -TimeoutSec 300                       # appels longs (100 s par défaut)
Get-ADTechConnection                                 # connexion en cours
Disconnect-ADTech
```

Les paramètres OAuth2 (`-TokenUrl`, `-ClientId`, `-Scope`…) peuvent aussi être changés à la connexion.

Après une réponse `429` ou `503`, le module réessaie automatiquement, 2 fois par défaut. Utiliser `-MaxRetry 0` pour désactiver ces essais.

## Dépannage

| Message | Solution |
|---|---|
| `Le dossier … existe déjà` | Ajouter `-Force` |
| Chemin de `-OutputPath` introuvable | Créer le dossier avant de lancer le script |
| `Aucun certificat … dans Cert:\CurrentUser\My` | Vérifier le nom ou l'empreinte : `Get-ChildItem Cert:\CurrentUser\My` |
| `Certificat … sans clé privée` | Réimporter le certificat au format `.pfx` |
| `Non connecté` ou `Certificat client requis` | Le module a été généré sans certificat : utiliser `Connect-ADTech -CertificateSubject …` |
| `HTTP 401` ou `HTTP 403` | L'API refuse l'appel. Le message indique le certificat et le client OAuth2 utilisés : vérifier qu'ils sont autorisés, ainsi que le scope et l'audience |
| `Secret du client … requis` | Ajouter `-ClientSecret` à `Connect-…` |
| `Jeton OAuth2 refusé … invalid_client` | Vérifier l'identifiant et le secret (dans un script, l'écrire entre apostrophes : entre guillemets, PowerShell remplace `$…`). S'ils sont bons, essayer `-ClientAuthentication Body` |
| `Jeton OAuth2 refusé … invalid_scope` | Corriger `-Scope` |
| `Serveur de jetons injoignable` | Vérifier `-TokenUrl`, le réseau et le certificat du serveur |
| `Le document déclare une authentification OAuth2` | Avertissement : relancer la génération avec `-OAuth2` si l'API l'exige |
| `Aucun document OpenAPI trouvé` | Relancer avec `-Verbose`, ou donner directement l'URL du JSON : `https://adtech.corp/swagger/v1.0/swagger.json` |
| Erreur de certificat du serveur (SSL/TLS) | Installer l'autorité de certification de l'API sur le poste |
