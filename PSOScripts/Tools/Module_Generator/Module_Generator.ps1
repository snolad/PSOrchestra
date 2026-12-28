#Requires -Version 5.1

<#
.SYNOPSIS
    Génère un module PowerShell (5.1 et 7) qui expose chaque route d'une API à partir de son document Swagger / OpenAPI.

.DESCRIPTION
    Lit un document OpenAPI 3.x ou Swagger 2.0 (JSON), depuis une URL ou un fichier, puis écrit
    <OutputPath>\<ModuleName>\<ModuleName>.psm1 et .psd1. Le module généré contient :

      Connect-<Prefix>          URL de base de l'API et authentification : certificat client (mTLS) et/ou OAuth2 (bearer token)
      Disconnect-<Prefix>       oublie la connexion
      Get-<Prefix>Connection    connexion en cours (URL, certificat, OAuth2)
      Verbe-<Prefix><Nom>       une fonction par opération (route + méthode HTTP) : paramètres typés,
                                aide tirée du document, -WhatIf/-Confirm pour POST, PUT, PATCH et DELETE
      Invoke-<Prefix>Api        appel libre de n'importe quelle route (même absente du document)
      Get-<Prefix>Operation     liste des opérations générées (fonction, méthode, route)
      Get-<Prefix>LastResponse  code HTTP, en-têtes et contenu de la dernière réponse

    -Uri accepte l'URL du document JSON ou celle de la page Swagger UI (.../swagger/index.html) : le document est
    alors cherché dans la configuration de la page, puis aux emplacements usuels (v1/swagger.json, openapi.json...).

    Le certificat donné ici (-CertificateSubject, -CertificateThumbprint ou -Certificate) sert à télécharger le
    document ; son sujet ou son empreinte devient aussi le certificat par défaut de Connect-<Prefix>.

    API protégée par OAuth2 : ajouter -OAuth2 (implicite dès qu'un autre paramètre OAuth2 est donné). L'URL du serveur de
    jetons et le type d'octroi sont lus dans le document (securitySchemes / securityDefinitions) s'il les déclare ;
    -TokenUrl et -GrantType les imposent. Le module généré demande le jeton à la connexion, l'envoie dans l'en-tête
    « Authorization: Bearer », et le renouvelle avant son expiration ou après une réponse 401.
    Octrois pris en charge : client_credentials et password. Pour les autres (authorization_code, device_code...),
    obtenir le jeton par ailleurs et le donner à Connect-<Prefix> -AccessToken.

    Aucun secret n'est écrit dans le module : -ClientSecret et -AccessToken, donnés ici, ne servent qu'à télécharger un
    document lui-même protégé ; le secret est à redonner à Connect-<Prefix>.

    Le générateur ne fait que lire l'API (GET du document) : il n'appelle aucune de ses routes. Avec -ClientSecret,
    il demande en plus un jeton à -TokenUrl.

.PARAMETER Uri
    URL du document OpenAPI (JSON) ou de la page Swagger UI.

.PARAMETER Path
    Chemin d'un document OpenAPI (JSON) déjà téléchargé.

.PARAMETER ModuleName
    Nom du module. Par défaut : premier élément du nom d'hôte (adtech.corp -> Adtech) ou nom du fichier.

.PARAMETER Prefix
    Préfixe des noms de fonctions (Get-<Prefix>User...). Par défaut : le nom du module.

.PARAMETER OutputPath
    Dossier dans lequel créer le dossier du module. Par défaut : le dossier courant.

.PARAMETER BaseUri
    URL de base des appels, enregistrée comme valeur par défaut de Connect-<Prefix>. Par défaut : "servers" (OpenAPI 3),
    "host"/"basePath" (Swagger 2), sinon l'URL du document sans la partie /swagger/...

.PARAMETER CertificateSubject
    Certificat client cherché par sujet (CN), sujet complet ou nom convivial, dans Cert:\CurrentUser\My puis
    Cert:\LocalMachine\My. Exemple : psorchestra-client.

.PARAMETER CertificateThumbprint
    Certificat client cherché par empreinte, dans les mêmes magasins.

.PARAMETER Certificate
    Certificat client (avec clé privée).

.PARAMETER SkipCertificateCheck
    N'effectue pas la validation du certificat serveur lors du téléchargement du document (labo uniquement).

.PARAMETER OAuth2
    L'API attend un jeton OAuth2 (bearer token). Implicite si un autre paramètre OAuth2 est donné.

.PARAMETER TokenUrl
    URL du serveur de jetons (token endpoint). Par défaut : tokenUrl du document.
    Exemples : https://sso.corp/realms/prod/protocol/openid-connect/token (Keycloak), https://adfs.corp/adfs/oauth2/token
    (ADFS), https://login.microsoftonline.com/<tenant>/oauth2/v2.0/token (Entra ID).

.PARAMETER GrantType
    client_credentials (compte de service, défaut) ou password (utilisateur et mot de passe).

.PARAMETER ClientId
    Identifiant client par défaut, enregistré dans le module.

.PARAMETER Scope
    Scopes demandés par défaut. Sans ce paramètre, aucun scope n'est envoyé.

.PARAMETER ClientAuthentication
    Façon dont le client s'authentifie auprès du serveur de jetons :
      Basic        en-tête Authorization: Basic (client_secret_basic, défaut)
      Body         client_id et client_secret dans le corps (client_secret_post)
      Certificate  certificat client, sans secret (tls_client_auth) : celui de Connect-<Prefix>

.PARAMETER TokenParameters
    Champs supplémentaires de la demande de jeton, enregistrés en clair dans le module (donc jamais de secret).
    Exemples : @{ audience = 'https://api.corp' } (Auth0), @{ resource = 'https://api.corp' } (ADFS).

.PARAMETER ClientSecret
    Secret client, utilisé avec -Uri, -TokenUrl et -ClientId pour télécharger un document protégé. Non enregistré.

.PARAMETER AccessToken
    Jeton déjà obtenu, utilisé pour télécharger un document protégé. Non enregistré.

.PARAMETER OperationNames
    Noms imposés, par opération : clé "METHODE /route" ou operationId, valeur "Verbe-Nom".
    Exemple : @{ 'POST /scripts/{workerName}/{name}' = 'Start-PSOScript' }

.PARAMETER ModuleVersion
    Version écrite dans le manifeste. Par défaut 1.0.0.

.PARAMETER Force
    Remplace un module déjà généré dans le dossier de sortie.

.EXAMPLE
    .\Module_Generator.ps1 -Uri https://adtech.corp/swagger/index.html -ModuleName ADTech -CertificateSubject psorchestra-client

    Import-Module .\ADTech -Force
    Connect-ADTech                  # URL et certificat par défaut, ceux de la génération
    Get-ADTechOperation             # liste des fonctions générées
    Get-Help Get-ADTechUser -Full

.EXAMPLE
    .\Module_Generator.ps1 -Path .\swagger.json -ModuleName PSOrchestra -Prefix PSO `
        -OperationNames @{ 'GET /jobs/{id}' = 'Get-PSOJob'; 'POST /scripts/{workerName}/{name}' = 'Start-PSOScript' }

.EXAMPLE
    .\Module_Generator.ps1 -Uri https://crm.corp/swagger/index.html -ModuleName CRM -OAuth2 `
        -TokenUrl https://sso.corp/realms/prod/protocol/openid-connect/token -ClientId crm-batch -Scope crm.read, crm.write

    Import-Module .\CRM -Force
    Connect-CRM -ClientSecret (Read-Host 'Secret' -AsSecureString)
    # Sans interaction, depuis une variable d'environnement :
    Connect-CRM -ClientSecret (ConvertTo-SecureString $env:PSO_SECRET_PROD_CRM -AsPlainText -Force)

.EXAMPLE
    .\Module_Generator.ps1 -Path .\swagger.json -ModuleName CRM -OAuth2 -ClientAuthentication Certificate `
        -ClientId crm-batch -CertificateSubject crm-client

    API OAuth2 dont le jeton est obtenu avec un certificat client. Le même certificat est présenté à l'API.
#>
[CmdletBinding(DefaultParameterSetName = 'Uri')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Uri', Position = 0)]
    [string]$Uri,

    [Parameter(Mandatory = $true, ParameterSetName = 'Path')]
    [string]$Path,

    [string]$ModuleName,
    [string]$Prefix,
    [string]$OutputPath = '.',
    [string]$BaseUri,
    [string]$CertificateSubject,
    [string]$CertificateThumbprint,
    [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
    [switch]$SkipCertificateCheck,

    [switch]$OAuth2,
    [string]$TokenUrl,
    [ValidateSet('client_credentials', 'password')]
    [string]$GrantType,
    [string]$ClientId,
    [string[]]$Scope,
    [ValidateSet('Basic', 'Body', 'Certificate')]
    [string]$ClientAuthentication = 'Basic',
    [hashtable]$TokenParameters,
    [securestring]$ClientSecret,
    [securestring]$AccessToken,

    [hashtable]$OperationNames,
    [string]$ModuleVersion = '1.0.0',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

# =====================================================================================================
# Code commun : copié tel quel dans le module généré, et chargé ici pour télécharger le document.
# Compatible Windows PowerShell 5.1 et PowerShell 7.
# =====================================================================================================
$SwgHelpers = @'
function Find-SwgClientCertificate {
    # Cherche un certificat client utilisable (clé privée, période de validité) dans CurrentUser\My puis LocalMachine\My.
    param([string]$Thumbprint, [string]$Subject)

    $all = @(Get-ChildItem -Path 'Cert:\CurrentUser\My', 'Cert:\LocalMachine\My' -ErrorAction SilentlyContinue)
    if ($Thumbprint) {
        # Les espaces, ":" et marques invisibles d'un copier-coller depuis certlm.msc sont tolérés, pas les autres caractères :
        # les retirer en silence donnerait une empreinte tronquée et un « certificat introuvable » trompeur.
        $clean = $Thumbprint -replace '[\s:\u200E\u200F\uFEFF]', ''
        if ($clean -match '[^0-9A-Fa-f]') {
            throw "Empreinte '$Thumbprint' invalide : caractère non hexadécimal ('$($Matches[0])')."
        }
        if ($clean.Length -ne 40) {
            throw "Empreinte '$Thumbprint' invalide : $($clean.Length) caractères hexadécimaux au lieu de 40."
        }
        $tp = $clean.ToUpperInvariant()
        $label = "d'empreinte $tp"
        $found = @($all | Where-Object { $_.Thumbprint -eq $tp })
    }
    else {
        $label = "'$Subject'"
        $found = @($all | Where-Object {
                $_.Subject -eq $Subject -or $_.Subject -eq "CN=$Subject" -or
                $_.Subject.StartsWith("CN=$Subject,", [System.StringComparison]::OrdinalIgnoreCase) -or
                $_.FriendlyName -eq $Subject
            })
    }

    if ($found.Count -eq 0) {
        throw "Aucun certificat $label dans Cert:\CurrentUser\My ni dans Cert:\LocalMachine\My."
    }
    $withKey = @($found | Where-Object { $_.HasPrivateKey })
    if ($withKey.Count -eq 0) {
        throw "Certificat $label trouvé, mais sans clé privée : il ne peut pas servir de certificat client."
    }
    $now = Get-Date
    $valid = @($withKey | Where-Object { $_.NotBefore -le $now -and $_.NotAfter -ge $now } | Sort-Object NotAfter -Descending)
    if ($valid.Count -eq 0) {
        throw "Certificat $label hors de sa période de validité (fin : $($withKey[0].NotAfter))."
    }
    if ($valid.Count -gt 1) {
        Write-Warning "$($valid.Count) certificats $label : utilisation de celui qui expire le plus tard ($($valid[0].Thumbprint))."
    }

    $cert = $valid[0]
    # Sans l'usage « Authentification du client », .NET ne présente pas le certificat : le serveur répond 401/403 sans autre indice.
    $eku = @($cert.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] })
    if ($eku.Count -gt 0 -and @($eku[0].EnhancedKeyUsages | Where-Object { $_.Value -eq '1.3.6.1.5.5.7.3.2' }).Count -eq 0) {
        Write-Warning "Le certificat $($cert.Subject) n'a pas l'usage « Authentification du client » (1.3.6.1.5.5.7.3.2) : il ne sera pas présenté au serveur."
    }
    $cert
}

function Format-SwgValue {
    # Valeur d'URL ou d'en-tête : booléens en minuscules, dates ISO 8601, nombres sans séparateur régional.
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [System.Management.Automation.SwitchParameter]) { $Value = $Value.IsPresent }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [datetime]) { return $Value.ToString('o') }
    if ($Value -is [System.Array]) { return (@($Value | ForEach-Object { Format-SwgValue $_ }) -join ',') }
    [System.Convert]::ToString($Value, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Invoke-SwgWebRequest {
    # Invoke-WebRequest pour 5.1 et 7 : TLS 1.2 et validation du certificat serveur désactivable sous 5.1.
    param([hashtable]$Params, [switch]$SkipCertificateCheck)

    $ProgressPreference = 'SilentlyContinue'
    if ($PSVersionTable.PSEdition -eq 'Core') {
        if ($SkipCertificateCheck) { $Params['SkipCertificateCheck'] = $true }
        return (Invoke-WebRequest @Params)
    }

    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    $previous = [System.Net.ServicePointManager]::ServerCertificateValidationCallback
    if ($SkipCertificateCheck) {
        if (-not ('SwaggerModule.TrustAllCertificates' -as [type])) {
            Add-Type -TypeDefinition 'namespace SwaggerModule { public static class TrustAllCertificates { public static bool Validate(object s, System.Security.Cryptography.X509Certificates.X509Certificate c, System.Security.Cryptography.X509Certificates.X509Chain ch, System.Net.Security.SslPolicyErrors e) { return true; } } }'
        }
        $method = ('SwaggerModule.TrustAllCertificates' -as [type]).GetMethod('Validate')
        [System.Net.ServicePointManager]::ServerCertificateValidationCallback = [System.Delegate]::CreateDelegate([System.Net.Security.RemoteCertificateValidationCallback], $method)
    }
    try { Invoke-WebRequest @Params }
    finally {
        if ($SkipCertificateCheck) { [System.Net.ServicePointManager]::ServerCertificateValidationCallback = $previous }
    }
}

function Get-SwgContentType {
    param($Response)
    try { (@($Response.Headers['Content-Type']) -join ';') } catch { '' }
}

function Get-SwgResponseText {
    # Décode le corps en UTF-8 (ou selon le charset annoncé) : Windows PowerShell 5.1 prend sinon ISO-8859-1.
    param($Response)
    $bytes = $Response.RawContentStream.ToArray()
    if ($bytes.Length -eq 0) { return '' }
    $encoding = [System.Text.Encoding]::UTF8
    if ((Get-SwgContentType $Response) -match 'charset\s*=\s*"?([\w\-]+)') {
        try { $encoding = [System.Text.Encoding]::GetEncoding($Matches[1]) } catch { }
    }
    $encoding.GetString($bytes).TrimStart([char]0xFEFF)
}

function ConvertFrom-SwgResponse {
    # JSON -> objets, texte -> chaîne, autre -> octets.
    param($Response)
    $contentType = Get-SwgContentType $Response
    if ($contentType -and $contentType -notmatch 'json|^text/|xml|javascript|html|yaml|problem') {
        $bytes = $Response.RawContentStream.ToArray()
        if ($bytes.Length -gt 0) { return , $bytes }
        return
    }
    $text = Get-SwgResponseText $Response
    if ([string]::IsNullOrWhiteSpace($text)) { return }
    if ($contentType -match 'json' -or (-not $contentType -and $text.TrimStart() -match '^[\[{]')) {
        try { return ($text | ConvertFrom-Json) } catch { return $text }
    }
    $text
}

function Get-SwgErrorText {
    # Corps d'une réponse d'erreur HTTP.
    param($ErrorRecord, $Response)
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) { return $ErrorRecord.ErrorDetails.Message }
    if ($Response -is [System.Net.HttpWebResponse]) {
        # Windows PowerShell 5.1 ne renseigne pas toujours ErrorDetails : lire le corps de la réponse d'erreur
        try {
            $stream = $Response.GetResponseStream()
            if ($stream.CanSeek) { $stream.Position = 0 }
            return (New-Object System.IO.StreamReader -ArgumentList $stream, ([System.Text.Encoding]::UTF8)).ReadToEnd()
        }
        catch { }
    }
    ''
}

function Get-SwgErrorDetail {
    # Résumé lisible d'un corps d'erreur (ProblemDetails, erreur OAuth2...), limité à 1000 caractères.
    param([string]$Text)
    $detail = $Text
    if ($Text) {
        try {
            $j = $Text | ConvertFrom-Json -ErrorAction Stop
            $parts = @(@($j.title, $j.detail, $j.message, $j.error, $j.error_description) | Where-Object { $_ })
            if ($j.errors) { $parts += (ConvertTo-Json -InputObject $j.errors -Depth 5 -Compress) }
            if ($parts.Count) { $detail = $parts -join ' - ' }
        }
        catch { }
    }
    if ($detail.Length -gt 1000) { $detail = $detail.Substring(0, 1000) + '...' }
    $detail
}

function ConvertFrom-SwgSecureString {
    param([securestring]$Value)
    (New-Object System.Net.NetworkCredential -ArgumentList '', $Value).Password
}

function Request-SwgToken {
    # Demande un jeton au serveur OAuth2. Renvoie AccessToken, ExpiresAt et RenewAt (ces deux derniers $null si la durée est inconnue).
    param([hashtable]$OAuth, $Certificate, [switch]$SkipCertificateCheck, [int]$TimeoutSec)

    # -Debug ferait écrire à Invoke-WebRequest (PowerShell 7) le corps de la demande, donc le secret
    $DebugPreference = 'SilentlyContinue'

    $fields = [ordered]@{ grant_type = $OAuth.GrantType }
    if ($OAuth.GrantType -eq 'password') {
        $fields['username'] = $OAuth.Credential.UserName
        $fields['password'] = ConvertFrom-SwgSecureString $OAuth.Credential.Password
    }
    if ($OAuth.Scope) { $fields['scope'] = @($OAuth.Scope) -join ' ' }
    if ($OAuth.TokenParameters) { foreach ($k in $OAuth.TokenParameters.Keys) { $fields[[string]$k] = Format-SwgValue $OAuth.TokenParameters[$k] } }

    $h = @{ Accept = 'application/json' }
    $basicEncoded = $null
    if ($OAuth.ClientSecret -and $OAuth.ClientAuthentication -eq 'Basic') {
        # Identifiant et secret envoyés tels quels, comme Postman et curl. La RFC 6749 (§2.3.1) demande de les encoder comme
        # dans un formulaire, mais beaucoup de serveurs ne décodent pas : la forme encodée n'est essayée qu'après un refus.
        $secret = ConvertFrom-SwgSecureString $OAuth.ClientSecret
        $toBasic = { param($Id, $Value) 'Basic ' + [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes("${Id}:$Value")) }
        $basicRaw = & $toBasic $OAuth.ClientId $secret
        $basicEncoded = & $toBasic ([System.Uri]::EscapeDataString($OAuth.ClientId)) ([System.Uri]::EscapeDataString($secret))
        $h['Authorization'] = $(if ($OAuth.BasicEncoded) { $basicEncoded } else { $basicRaw })
    }
    else {
        $fields['client_id'] = $OAuth.ClientId
        if ($OAuth.ClientSecret -and $OAuth.ClientAuthentication -eq 'Body') { $fields['client_secret'] = ConvertFrom-SwgSecureString $OAuth.ClientSecret }
    }

    $form = @(foreach ($k in $fields.Keys) { [System.Uri]::EscapeDataString($k) + '=' + [System.Uri]::EscapeDataString([string]$fields[$k]) }) -join '&'
    $p = @{
        Uri = $OAuth.TokenUrl; Method = 'Post'; Headers = $h; UseBasicParsing = $true; ErrorAction = 'Stop'
        ContentType = 'application/x-www-form-urlencoded'; Body = [System.Text.Encoding]::ASCII.GetBytes($form)
    }
    if ($OAuth.ClientAuthentication -eq 'Certificate' -and $Certificate) { $p.Certificate = $Certificate }
    if ($TimeoutSec -gt 0) { $p.TimeoutSec = $TimeoutSec }

    Write-Verbose "Demande de jeton OAuth2 ($($OAuth.GrantType), client $($OAuth.ClientId)) à $($OAuth.TokenUrl)"
    $response = $null
    while (-not $response) {
        try { $response = Invoke-SwgWebRequest -Params $p -SkipCertificateCheck:$SkipCertificateCheck }
        catch {
            $r = $null
            try { $r = $_.Exception.Response } catch { }
            if (-not $r) { throw "Serveur de jetons injoignable ($($OAuth.TokenUrl)) : $($_.Exception.Message)" }
            $status = [int]$r.StatusCode
            $text = Get-SwgErrorText $_ $r
            if ($basicEncoded -and $h['Authorization'] -cne $basicEncoded -and ($status -eq 401 -or $text -match 'invalid_client')) {
                Write-Verbose "HTTP $status : nouvel essai avec l'identifiant et le secret encodés (RFC 6749)."
                $h['Authorization'] = $basicEncoded
                continue
            }
            throw "Jeton OAuth2 refusé par $($OAuth.TokenUrl) : HTTP $status $(Get-SwgErrorDetail $text) [client $($OAuth.ClientId), authentification $($OAuth.ClientAuthentication)]"
        }
    }
    # Forme acceptée retenue pour les renouvellements
    if ($basicEncoded) { $OAuth.BasicEncoded = $h['Authorization'] -ceq $basicEncoded }

    $json = $null
    try { $json = Get-SwgResponseText $response | ConvertFrom-Json } catch { }
    if (-not $json -or -not $json.access_token) { throw "La réponse de $($OAuth.TokenUrl) ne contient pas d'access_token : vérifier l'URL du serveur de jetons." }

    $expiresAt = $null
    $renewAt = $null
    $seconds = 0
    if ([int]::TryParse([string]$json.expires_in, [ref]$seconds) -and $seconds -gt 0) {
        $now = Get-Date
        $expiresAt = $now.AddSeconds($seconds)
        $renewAt = $now.AddSeconds($seconds - [math]::Min(60.0, $seconds * 0.1))
    }
    [pscustomobject]@{ AccessToken = [string]$json.access_token; ExpiresAt = $expiresAt; RenewAt = $renewAt }
}
'@

# =====================================================================================================
# Partie propre au module généré (connexion, requêtes, fonctions publiques communes).
# Les marqueurs __XXX__ sont remplacés à la génération.
# =====================================================================================================
$SwgRuntime = @'
$script:Prefix = __PREFIX_LITERAL__
$script:DefaultBaseUri = __BASEURI__
$script:DefaultCertificateSubject = __CERTSUBJECT__
$script:DefaultCertificateThumbprint = __CERTTHUMBPRINT__
$script:DefaultOAuth2 = __OAUTH2__
$script:DefaultTokenUrl = __TOKENURL__
$script:DefaultGrantType = __GRANTTYPE__
$script:DefaultClientId = __CLIENTID__
$script:DefaultScope = __SCOPE__
$script:DefaultClientAuthentication = __CLIENTAUTH__
$script:DefaultTokenParameters = __TOKENPARAMETERS__
$script:Connection = $null
$script:LastResponse = $null

function Get-SwgRetryAfter {
    # Délai Retry-After en secondes (5.1 : HttpWebResponse, 7 : HttpResponseMessage), ou $null.
    param($Response)
    try {
        if ($Response -is [System.Net.HttpWebResponse]) {
            $n = 0
            if ([int]::TryParse([string]$Response.Headers['Retry-After'], [ref]$n)) { return $n }
            return $null
        }
        $retryAfter = $Response.Headers.RetryAfter
        if ($retryAfter -and $retryAfter.Delta) { return [int][math]::Ceiling($retryAfter.Delta.Value.TotalSeconds) }
        if ($retryAfter -and $retryAfter.Date) { return [int][math]::Max(1, [math]::Ceiling(($retryAfter.Date.Value - [DateTimeOffset]::Now).TotalSeconds)) }
    }
    catch { }
    $null
}

function ConvertTo-SwgDictionary {
    # Hashtable ou objet -> dictionnaire ordonné (copie) ; $null pour un autre type.
    param($InputObject)
    if ($InputObject -is [System.Collections.IDictionary]) {
        $d = [ordered]@{}
        foreach ($k in $InputObject.Keys) { $d[$k] = $InputObject[$k] }
        return $d
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $d = [ordered]@{}
        foreach ($p in $InputObject.PSObject.Properties) { $d[$p.Name] = $p.Value }
        return $d
    }
    $null
}

function Get-SwgChallenge {
    # En-tête WWW-Authenticate d'une réponse 401/403 : les API bearer y donnent souvent la seule explication du refus.
    param($Response)
    try {
        if ($Response -is [System.Net.HttpWebResponse]) { return [string]$Response.Headers['WWW-Authenticate'] }
        return [string]$Response.Headers.WwwAuthenticate
    }
    catch { '' }
}

function Get-SwgAccessToken {
    # Jeton de la connexion, renouvelé s'il expire bientôt ou si -Force.
    param($Connection, [switch]$Force)
    $o = $Connection.OAuth
    if ($o.Renewable -and ($Force -or -not $o.AccessToken -or ($o.RenewAt -and (Get-Date) -ge $o.RenewAt))) {
        $token = Request-SwgToken -OAuth $o -Certificate $Connection.Certificate -SkipCertificateCheck:$Connection.SkipCertificateCheck -TimeoutSec $Connection.TimeoutSec
        $o.AccessToken = $token.AccessToken
        $o.ExpiresAt = $token.ExpiresAt
        $o.RenewAt = $token.RenewAt
    }
    $o.AccessToken
}

function Invoke-SwgRequest {
    # Appel HTTP de l'API avec la connexion courante. Renvoie le contenu de la réponse ; lève une erreur pour un code >= 400.
    param(
        [string]$Method,
        [string]$Path,
        [System.Collections.IDictionary]$Query,
        [System.Collections.IDictionary]$Headers,
        $Body,
        [string]$BodyMode = 'json',
        [string]$ContentType,
        [string]$InFile,
        [string]$OutFile
    )

    if (-not $script:Connection) {
        # Connexion automatique si les valeurs par défaut suffisent : en OAuth2, seulement quand aucun secret n'est requis
        $canConnect = $script:DefaultBaseUri -and ($script:DefaultCertificateSubject -or $script:DefaultCertificateThumbprint)
        if ($script:DefaultOAuth2) {
            $canConnect = $canConnect -and $script:DefaultTokenUrl -and $script:DefaultClientId -and
            $script:DefaultGrantType -eq 'client_credentials' -and $script:DefaultClientAuthentication -eq 'Certificate'
        }
        if ($canConnect) {
            Write-Verbose "Connexion automatique avec les valeurs par défaut du module."
            & "Connect-$($script:Prefix)"
        }
        else {
            throw "Non connecté : appeler d'abord Connect-$($script:Prefix)."
        }
    }
    $c = $script:Connection

    $url = $c.BaseUri.TrimEnd('/') + '/' + $Path.TrimStart('/')
    if ($Query -and $Query.Count -gt 0) {
        $pairs = foreach ($key in $Query.Keys) {
            foreach ($value in @($Query[$key])) {
                if ($null -ne $value) {
                    [System.Uri]::EscapeDataString([string]$key) + '=' + [System.Uri]::EscapeDataString((Format-SwgValue $value))
                }
            }
        }
        if ($pairs) { $url += $(if ($url.Contains('?')) { '&' } else { '?' }) + (@($pairs) -join '&') }
    }

    $h = @{ Accept = 'application/json, */*;q=0.8' }
    if ($c.Headers) { foreach ($k in $c.Headers.Keys) { $h[$k] = [string]$c.Headers[$k] } }
    if ($Headers) { foreach ($k in $Headers.Keys) { $h[$k] = Format-SwgValue $Headers[$k] } }
    # Un en-tête Authorization donné explicitement l'emporte sur le jeton de la connexion
    $useToken = $c.OAuth -and -not $h.ContainsKey('Authorization')
    if ($useToken) { $h['Authorization'] = 'Bearer ' + (Get-SwgAccessToken $c) }

    $p = @{ Uri = $url; Method = $Method; Headers = $h; UseBasicParsing = $true; ErrorAction = 'Stop' }
    if ($c.Certificate) { $p.Certificate = $c.Certificate }
    if ($c.TimeoutSec -gt 0) { $p.TimeoutSec = $c.TimeoutSec }

    if ($PSBoundParameters.ContainsKey('Body') -and $null -ne $Body) {
        switch ($BodyMode) {
            'json' {
                $json = if ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Depth 20 -Compress }
                $p.Body = [System.Text.Encoding]::UTF8.GetBytes($json)
                $p.ContentType = $(if ($ContentType) { $ContentType } else { 'application/json' })
                if ($p.ContentType -notmatch 'charset') { $p.ContentType += '; charset=utf-8' }
            }
            'text' {
                $p.Body = [System.Text.Encoding]::UTF8.GetBytes([string]$Body)
                $p.ContentType = $(if ($ContentType) { $ContentType } else { 'text/plain' })
                if ($p.ContentType -notmatch 'charset') { $p.ContentType += '; charset=utf-8' }
            }
            'form' {
                $form = ConvertTo-SwgDictionary $Body
                if ($null -eq $form) { $p.Body = $Body }
                else {
                    $p.Body = @{}
                    foreach ($k in $form.Keys) { $p.Body[$k] = Format-SwgValue $form[$k] }
                }
                $p.ContentType = 'application/x-www-form-urlencoded'
            }
            'multipart' {
                if ($PSVersionTable.PSEdition -ne 'Core') {
                    throw "Envoi multipart/form-data non pris en charge par Windows PowerShell 5.1 : utiliser PowerShell 7."
                }
                $form = ConvertTo-SwgDictionary $Body
                $p.Form = @{}
                foreach ($k in $form.Keys) {
                    $v = $form[$k]
                    $p.Form[$k] = $(if ($v -is [System.IO.FileInfo] -or $v -is [System.Array]) { $v } else { Format-SwgValue $v })
                }
            }
            default { throw "Mode de corps inconnu : $BodyMode." }
        }
    }
    if ($InFile) {
        $p.InFile = $InFile
        $p.ContentType = $(if ($ContentType) { $ContentType } else { 'application/octet-stream' })
    }
    if ($OutFile) { $p.OutFile = $OutFile; $p.PassThru = $true }

    Write-Verbose "$Method $url"
    $attempt = 0
    $renewed = $false
    while ($true) {
        try {
            $response = Invoke-SwgWebRequest -Params $p -SkipCertificateCheck:$c.SkipCertificateCheck
            break
        }
        catch {
            $err = $_
            $r = $null
            try { $r = $err.Exception.Response } catch { }
            if (-not $r) {
                # Pas de réponse HTTP : DNS, connexion refusée, négociation TLS (certificat serveur non approuvé...)
                throw
            }

            $status = [int]$r.StatusCode
            $retryAfter = Get-SwgRetryAfter $r
            if ($status -eq 401 -and $useToken -and $c.OAuth.Renewable -and -not $renewed) {
                # Jeton révoqué ou expiré plus tôt qu'annoncé : un seul nouvel essai, avec un jeton neuf
                $renewed = $true
                Write-Verbose "HTTP 401 : renouvellement du jeton OAuth2 et nouvel essai."
                $h['Authorization'] = 'Bearer ' + (Get-SwgAccessToken $c -Force)
                continue
            }
            if (($status -eq 429 -or $status -eq 503) -and $attempt -lt $c.MaxRetry) {
                $attempt++
                $delay = $(if ($retryAfter) { $retryAfter } else { [int][math]::Pow(2, $attempt) })
                Write-Warning "HTTP $status sur $Method $url : nouvel essai $attempt/$($c.MaxRetry) dans $delay s."
                Start-Sleep -Seconds $delay
                continue
            }

            $text = Get-SwgErrorText $err $r
            $detail = Get-SwgErrorDetail $text
            if ($status -eq 401 -or $status -eq 403) {
                $who = $(if ($c.Certificate) { "certificat présenté : $($c.Certificate.Subject) ($($c.Certificate.Thumbprint))" } else { 'aucun certificat client' })
                if ($c.OAuth) {
                    $who += $(if (-not $useToken) { ', en-tête Authorization fourni par l''appelant' }
                        elseif ($c.OAuth.Renewable) { ", jeton OAuth2 du client $($c.OAuth.ClientId), scope : $(if ($c.OAuth.Scope) { @($c.OAuth.Scope) -join ' ' } else { 'aucun' })" }
                        else { ', jeton OAuth2 fourni par -AccessToken (non renouvelable, peut-être expiré)' })
                    $challenge = Get-SwgChallenge $r
                    if ($challenge) { $who += ", WWW-Authenticate : $challenge" }
                }
                $detail = ($detail + " [$who]").Trim()
            }

            $script:LastResponse = [pscustomobject]@{
                StatusCode = $status
                Method     = $Method
                Uri        = $url
                Headers    = $null
                Content    = $text
                RetryAfter = $retryAfter
            }
            $category = switch ($status) {
                400 { 'InvalidArgument' }
                401 { 'AuthenticationError' }
                403 { 'PermissionDenied' }
                404 { 'ObjectNotFound' }
                409 { 'ResourceExists' }
                429 { 'LimitsExceeded' }
                default { if ($status -ge 500) { 'ResourceUnavailable' } else { 'InvalidOperation' } }
            }
            $message = "HTTP $status ($([System.Net.HttpStatusCode]$status)) - $Method $url"
            if ($detail) { $message += " : $detail" }
            $record = New-Object System.Management.Automation.ErrorRecord -ArgumentList @(
                (New-Object System.Exception -ArgumentList $message, $err.Exception),
                "Http$status",
                [System.Management.Automation.ErrorCategory]$category,
                $script:LastResponse)
            throw $record
        }
    }

    $responseHeaders = [ordered]@{}
    foreach ($k in $response.Headers.Keys) { $responseHeaders[$k] = (@($response.Headers[$k]) -join ', ') }
    $content = $null
    if (-not $OutFile) { $content = ConvertFrom-SwgResponse $response }
    $script:LastResponse = [pscustomobject]@{
        StatusCode = [int]$response.StatusCode
        Method     = $Method
        Uri        = $url
        Headers    = $responseHeaders
        Content    = $content
        RetryAfter = $null
    }

    if ($OutFile) { return (Get-Item -LiteralPath $OutFile) }
    if ($content -is [byte[]]) { return , $content }
    $content
}

function Invoke-SwgOperation {
    # Répartit les paramètres liés d'une fonction générée entre chemin, requête, en-têtes et corps, puis appelle l'API.
    param([hashtable]$Operation, [System.Collections.IDictionary]$BoundParameters)

    $path = $Operation.Path
    $query = [ordered]@{}
    $headers = @{}
    $properties = [ordered]@{}
    foreach ($name in $Operation.Params.Keys) {
        if (-not $BoundParameters.ContainsKey($name)) { continue }
        $location = $Operation.Params[$name][0]
        $original = $Operation.Params[$name][1]
        $value = $BoundParameters[$name]
        if ($value -is [System.Management.Automation.SwitchParameter]) { $value = $value.IsPresent }
        switch ($location) {
            'path' { $path = $path.Replace('{' + $original + '}', [System.Uri]::EscapeDataString((Format-SwgValue $value))) }
            'query' { $query[$original] = $value }
            'header' { $headers[$original] = $value }
            'body' { $properties[$original] = $value }
            'file' { $properties[$original] = @($value | ForEach-Object { Get-Item -LiteralPath $_ }) }
        }
    }

    $request = @{
        Method      = $Operation.Method
        Path        = $path
        Query       = $query
        Headers     = $headers
        BodyMode    = $Operation.BodyMode
        ContentType = $Operation.ContentType
    }

    if ($BoundParameters.ContainsKey('Body')) {
        $body = ConvertTo-SwgDictionary $BoundParameters['Body']
        if ($null -eq $body) {
            if ($properties.Count) { Write-Warning "-Body n'est pas un objet : les paramètres de corps $(@($properties.Keys) -join ', ') sont ignorés." }
            $request.Body = $BoundParameters['Body']
        }
        else {
            foreach ($k in $properties.Keys) { $body[$k] = $properties[$k] }
            $request.Body = $body
        }
    }
    elseif ($properties.Count) {
        $request.Body = $properties
    }
    if ($BoundParameters.ContainsKey('InFile')) { $request.InFile = (Resolve-Path -LiteralPath $BoundParameters['InFile']).ProviderPath }
    if ($BoundParameters.ContainsKey('OutFile')) { $request.OutFile = $BoundParameters['OutFile'] }

    Invoke-SwgRequest @request
}

function Connect-__PREFIX__ {
<#
.SYNOPSIS
    Définit l'URL de base de l'API et l'authentification (certificat client mTLS, OAuth2) utilisées par les fonctions du module.
.DESCRIPTION
    Le certificat est cherché dans Cert:\CurrentUser\My puis Cert:\LocalMachine\My ; il doit avoir sa clé privée
    et l'usage « Authentification du client ». Sans paramètre, reprend les valeurs enregistrées à la génération.

    OAuth2 (par défaut pour ce module : __OAUTH2_HELP__) : le jeton est demandé dès la connexion, envoyé dans l'en-tête
    « Authorization: Bearer » de chaque appel, puis renouvelé avant son expiration ou après une réponse 401. Le secret et
    le jeton restent en mémoire, dans la session. OAuth2 et certificat client peuvent être combinés.
.PARAMETER BaseUri
    URL de base de l'API. Par défaut : __BASEURI_HELP__
.PARAMETER CertificateSubject
    Sujet (CN), sujet complet ou nom convivial du certificat client.
.PARAMETER CertificateThumbprint
    Empreinte du certificat client.
.PARAMETER Certificate
    Certificat client (X509Certificate2 avec clé privée).
.PARAMETER NoCertificate
    Appels sans certificat client.
.PARAMETER SkipCertificateCheck
    Ne valide pas le certificat du serveur, API et serveur de jetons (labo uniquement).
.PARAMETER TokenUrl
    URL du serveur de jetons OAuth2 (token endpoint). Par défaut : __TOKENURL_HELP__
.PARAMETER GrantType
    client_credentials (compte de service) ou password (utilisateur donné par -Credential).
.PARAMETER ClientId
    Identifiant client OAuth2.
.PARAMETER ClientSecret
    Secret client OAuth2 (SecureString).
.PARAMETER Credential
    Utilisateur et mot de passe, pour l'octroi password uniquement.
.PARAMETER Scope
    Scopes demandés.
.PARAMETER ClientAuthentication
    Basic (secret en en-tête), Body (secret dans le corps) ou Certificate (certificat client, sans secret).
.PARAMETER TokenParameters
    Champs supplémentaires de la demande de jeton (audience, resource...). Remplace ceux de la génération.
.PARAMETER AccessToken
    Jeton déjà obtenu par ailleurs (SecureString), utilisé tel quel et non renouvelé.
.PARAMETER Headers
    En-têtes ajoutés à chaque appel.
.PARAMETER TimeoutSec
    Délai maximal d'un appel, en secondes. Par défaut 100.
.PARAMETER MaxRetry
    Nouveaux essais après une réponse 429 ou 503 (délai Retry-After si présent). Par défaut 2.
.PARAMETER PassThru
    Renvoie la connexion.
.EXAMPLE
    Connect-__PREFIX__ -CertificateSubject psorchestra-client
.EXAMPLE
    Connect-__PREFIX__ -TokenUrl https://sso.corp/oauth2/token -ClientId mon-client -ClientSecret (Read-Host 'Secret' -AsSecureString)
.EXAMPLE
    Connect-__PREFIX__ -AccessToken (ConvertTo-SecureString $jeton -AsPlainText -Force)
#>
    [CmdletBinding()]
    param(
        [string]$BaseUri = $script:DefaultBaseUri,
        [string]$CertificateSubject,
        [string]$CertificateThumbprint,
        [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
        [switch]$NoCertificate,
        [switch]$SkipCertificateCheck,
        [string]$TokenUrl = $script:DefaultTokenUrl,
        [ValidateSet('client_credentials', 'password')]
        [string]$GrantType = $script:DefaultGrantType,
        [string]$ClientId = $script:DefaultClientId,
        [securestring]$ClientSecret,
        [System.Management.Automation.PSCredential]$Credential,
        [string[]]$Scope = $script:DefaultScope,
        [ValidateSet('Basic', 'Body', 'Certificate')]
        [string]$ClientAuthentication = $script:DefaultClientAuthentication,
        [hashtable]$TokenParameters = $script:DefaultTokenParameters,
        [securestring]$AccessToken,
        [hashtable]$Headers,
        [int]$TimeoutSec = 100,
        [int]$MaxRetry = 2,
        [switch]$PassThru
    )

    $u = $null
    if (-not $BaseUri -or -not [System.Uri]::TryCreate($BaseUri, [System.UriKind]::Absolute, [ref]$u)) {
        throw "URL de base absente ou invalide ('$BaseUri') : préciser -BaseUri."
    }

    $useOAuth2 = $script:DefaultOAuth2 -or $AccessToken -or $TokenUrl -or $ClientId -or $ClientSecret -or $Credential
    $tokenByCertificate = $useOAuth2 -and -not $AccessToken -and $ClientAuthentication -eq 'Certificate'

    $cert = $null
    if ($Certificate) {
        if (-not $Certificate.HasPrivateKey) { throw "Le certificat $($Certificate.Subject) n'a pas de clé privée." }
        $cert = $Certificate
    }
    elseif ($CertificateThumbprint) { $cert = Find-SwgClientCertificate -Thumbprint $CertificateThumbprint }
    elseif ($CertificateSubject) { $cert = Find-SwgClientCertificate -Subject $CertificateSubject }
    elseif (-not $NoCertificate) {
        if ($script:DefaultCertificateThumbprint) { $cert = Find-SwgClientCertificate -Thumbprint $script:DefaultCertificateThumbprint }
        elseif ($script:DefaultCertificateSubject) { $cert = Find-SwgClientCertificate -Subject $script:DefaultCertificateSubject }
        elseif (-not $useOAuth2) {
            throw "Certificat client requis pour l'authentification mTLS : -CertificateSubject, -CertificateThumbprint ou -Certificate (ou -NoCertificate)."
        }
    }

    $oauth = $null
    if ($useOAuth2) {
        if ($AccessToken) {
            $oauth = @{ Renewable = $false; AccessToken = (ConvertFrom-SwgSecureString $AccessToken) }
        }
        else {
            $t = $null
            if (-not $TokenUrl -or -not [System.Uri]::TryCreate($TokenUrl, [System.UriKind]::Absolute, [ref]$t) -or $t.Scheme -notin 'http', 'https') {
                throw "URL du serveur de jetons absente ou invalide ('$TokenUrl') : préciser -TokenUrl (ou -AccessToken)."
            }
            if (-not $ClientId) { throw "Identifiant client OAuth2 requis : préciser -ClientId (ou -AccessToken)." }
            if ($tokenByCertificate -and -not $cert) { throw "-ClientAuthentication Certificate exige un certificat client : -CertificateSubject, -CertificateThumbprint ou -Certificate." }
            if ($GrantType -eq 'password' -and -not $Credential) { throw "L'octroi password exige -Credential." }
            if ($GrantType -eq 'client_credentials' -and -not $ClientSecret -and -not $tokenByCertificate) {
                throw "Secret du client '$ClientId' requis : préciser -ClientSecret (ou -AccessToken)."
            }
            if ($t.Scheme -eq 'http' -and -not $t.IsLoopback) { Write-Warning "Serveur de jetons en HTTP : le secret circule en clair vers $TokenUrl." }
            $oauth = @{
                Renewable            = $true
                TokenUrl             = $t.AbsoluteUri
                GrantType            = $GrantType
                ClientId             = $ClientId
                ClientSecret         = $ClientSecret
                Credential           = $Credential
                Scope                = $Scope
                ClientAuthentication = $ClientAuthentication
                TokenParameters      = $TokenParameters
                AccessToken          = $null
                ExpiresAt            = $null
                RenewAt              = $null
            }
        }
        if ($u.Scheme -eq 'http' -and -not $u.IsLoopback) { Write-Warning "API en HTTP : le jeton circule en clair vers $BaseUri." }
    }

    $connection = [pscustomobject]@{
        BaseUri              = $u.AbsoluteUri.TrimEnd('/')
        Certificate          = $cert
        OAuth                = $oauth
        SkipCertificateCheck = [bool]$SkipCertificateCheck
        Headers              = $Headers
        TimeoutSec           = $TimeoutSec
        MaxRetry             = $MaxRetry
    }
    # Premier jeton demandé tout de suite : un secret ou une URL erronés se voient ici, et la connexion précédente est conservée
    if ($oauth) { [void](Get-SwgAccessToken $connection) }
    $script:Connection = $connection
    Write-Verbose "Connecté à $($script:Connection.BaseUri)$(if ($cert) { " avec le certificat $($cert.Subject) ($($cert.Thumbprint))" })."
    if ($PassThru) { Get-__PREFIX__Connection }
}

function Disconnect-__PREFIX__ {
<#
.SYNOPSIS
    Oublie la connexion en cours.
#>
    [CmdletBinding()]
    param()
    $script:Connection = $null
}

function Get-__PREFIX__Connection {
<#
.SYNOPSIS
    Renvoie la connexion en cours (URL de base, certificat client, OAuth2), ou rien si non connecté. Ni secret ni jeton ne sont renvoyés.
#>
    [CmdletBinding()]
    param()
    $c = $script:Connection
    if (-not $c) { return }
    $modes = @($(if ($c.Certificate) { 'Certificat' }), $(if ($c.OAuth) { 'OAuth2' })) | Where-Object { $_ }
    [pscustomobject]@{
        BaseUri               = $c.BaseUri
        Authentication        = $(if ($modes) { @($modes) -join ' + ' } else { 'Aucune' })
        CertificateSubject    = $(if ($c.Certificate) { $c.Certificate.Subject })
        CertificateThumbprint = $(if ($c.Certificate) { $c.Certificate.Thumbprint })
        CertificateNotAfter   = $(if ($c.Certificate) { $c.Certificate.NotAfter })
        TokenUrl              = $(if ($c.OAuth) { $c.OAuth.TokenUrl })
        GrantType             = $(if ($c.OAuth) { $c.OAuth.GrantType })
        ClientId              = $(if ($c.OAuth) { $c.OAuth.ClientId })
        Scope                 = $(if ($c.OAuth) { @($c.OAuth.Scope) -join ' ' })
        TokenExpiresAt        = $(if ($c.OAuth) { $c.OAuth.ExpiresAt })
        SkipCertificateCheck  = $c.SkipCertificateCheck
        TimeoutSec            = $c.TimeoutSec
        MaxRetry              = $c.MaxRetry
    }
}

function Get-__PREFIX__LastResponse {
<#
.SYNOPSIS
    Renvoie la dernière réponse de l'API : code HTTP, URL, en-têtes et contenu (y compris pour une erreur).
.EXAMPLE
    (Get-__PREFIX__LastResponse).StatusCode
#>
    [CmdletBinding()]
    param()
    $script:LastResponse
}

function Get-__PREFIX__Operation {
<#
.SYNOPSIS
    Liste les opérations de l'API exposées par le module : fonction, méthode HTTP, route, résumé.
.PARAMETER Name
    Filtre (caractères génériques acceptés) sur le nom de la fonction, la route ou le résumé.
.EXAMPLE
    Get-__PREFIX__Operation *user*
#>
    [CmdletBinding()]
    param([Parameter(Position = 0)][string]$Name = '*')
    $script:Operations | Where-Object { $_.Name -like $Name -or $_.Path -like $Name -or $_.Summary -like $Name }
}

function Invoke-__PREFIX__Api {
<#
.SYNOPSIS
    Appelle n'importe quelle route de l'API avec la connexion courante.
.DESCRIPTION
    Pour une route absente du document OpenAPI, ou pour maîtriser exactement la requête.
    Renvoie le contenu de la réponse (objets pour du JSON) ; Get-__PREFIX__LastResponse donne le code HTTP et les en-têtes.
.PARAMETER Method
    Méthode HTTP.
.PARAMETER Path
    Route, relative à l'URL de base (ex. /users/42). Peut contenir une chaîne de requête.
.PARAMETER Query
    Paramètres de requête (une valeur tableau répète la clé).
.PARAMETER Headers
    En-têtes supplémentaires.
.PARAMETER Body
    Corps : objet ou hashtable (converti en JSON), ou chaîne JSON déjà formée.
.PARAMETER BodyMode
    json (défaut), form (x-www-form-urlencoded), multipart (PowerShell 7), text.
.PARAMETER ContentType
    Type de contenu du corps, si différent du défaut du mode.
.PARAMETER InFile
    Fichier envoyé tel quel comme corps.
.PARAMETER OutFile
    Fichier dans lequel écrire la réponse.
.EXAMPLE
    Invoke-__PREFIX__Api GET /health
.EXAMPLE
    Invoke-__PREFIX__Api POST /users -Body @{ name = 'jdupont' } -WhatIf
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS')]
        [string]$Method,

        [Parameter(Mandatory = $true, Position = 1)]
        [string]$Path,

        [System.Collections.IDictionary]$Query,
        [System.Collections.IDictionary]$Headers,
        [object]$Body,

        [ValidateSet('json', 'form', 'multipart', 'text')]
        [string]$BodyMode = 'json',

        [string]$ContentType,
        [string]$InFile,
        [string]$OutFile
    )
    if ($Method -notin 'GET', 'HEAD', 'OPTIONS' -and -not $PSCmdlet.ShouldProcess("$Method $Path")) { return }
    $request = @{ Method = $Method; Path = $Path; Query = $Query; Headers = $Headers; BodyMode = $BodyMode; ContentType = $ContentType; InFile = $InFile; OutFile = $OutFile }
    if ($PSBoundParameters.ContainsKey('Body')) { $request.Body = $Body }
    Invoke-SwgRequest @request
}
'@

# =====================================================================================================
# Outils du générateur
# =====================================================================================================

. ([scriptblock]::Create($SwgHelpers))

function ConvertTo-SwgLiteral {
    # Chaîne PowerShell entre apostrophes ; PowerShell traite aussi ‘ ’ ‚ ‛ comme apostrophes, à doubler également.
    param([string]$Text)
    if ($null -eq $Text) { return "''" }
    "'" + ($Text -replace "['\u2018\u2019\u201A\u201B]", '$0$0') + "'"
}

function Format-SwgHelp {
    # Texte d'aide sûr dans un bloc <# #>.
    param([string]$Text)
    if (-not $Text) { return '' }
    $t = ($Text -replace "`r`n|`r", "`n").Trim()
    $t = $t.Replace('#>', '#&gt;').Replace('<#', '&lt;#')
    ($t -split "`n") -join "`r`n"
}

function ConvertTo-SwgPascal {
    param([string]$Text)
    $parts = @($Text -split '[^A-Za-z0-9]+' | Where-Object { $_ })
    $result = ($parts | ForEach-Object { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) }) -join ''
    if ($result -match '^[0-9]') { $result = 'N' + $result }
    $result
}

function Split-SwgWords {
    # "getUserByID" -> get, User, By, ID
    param([string]$Text)
    $t = $Text -creplace '([a-z0-9])([A-Z])', '$1 $2' -creplace '([A-Z]+)([A-Z][a-z])', '$1 $2'
    @($t -split '[^A-Za-z0-9]+' | Where-Object { $_ })
}

function Resolve-SwgRef {
    # Suit les références internes "$ref": "#/components/schemas/X" (ou #/definitions/X, #/parameters/X...).
    param($Node)
    $guard = 0
    while ($null -ne $Node -and $Node -isnot [string] -and $Node.PSObject.Properties['$ref'] -and $guard -lt 32) {
        $ref = [string]$Node.'$ref'
        if (-not $ref.StartsWith('#/')) {
            Write-Warning "Référence externe non prise en charge : $ref"
            return $null
        }
        $current = $script:Spec
        foreach ($segment in $ref.Substring(2).Split('/')) {
            $segment = [System.Uri]::UnescapeDataString($segment.Replace('~1', '/').Replace('~0', '~'))
            $property = $current.PSObject.Properties[$segment]
            if (-not $property) { Write-Warning "Référence introuvable : $ref"; return $null }
            $current = $property.Value
        }
        $Node = $current
        $guard++
    }
    $Node
}

function Get-SwgSchemaInfo {
    # Propriétés (allOf fusionnés) et propriétés obligatoires d'un schéma objet.
    param($Schema, [int]$Depth = 0)
    $info = @{ Properties = [ordered]@{}; Required = @(); IsObject = $false }
    $s = Resolve-SwgRef $Schema
    if ($null -eq $s -or $Depth -gt 10) { return $info }
    if ($s.allOf) {
        foreach ($sub in @($s.allOf)) {
            $subInfo = Get-SwgSchemaInfo -Schema $sub -Depth ($Depth + 1)
            foreach ($k in $subInfo.Properties.Keys) { $info.Properties[$k] = $subInfo.Properties[$k] }
            $info.Required += $subInfo.Required
            if ($subInfo.IsObject) { $info.IsObject = $true }
        }
    }
    if ($s.properties) {
        $info.IsObject = $true
        foreach ($p in $s.properties.PSObject.Properties) { $info.Properties[$p.Name] = $p.Value }
    }
    if ($s.required) { $info.Required += @($s.required) }
    $info
}

function Get-SwgPsType {
    # Type PowerShell d'un schéma (ou d'un paramètre Swagger 2, qui porte type/format/items lui-même).
    param($Schema)
    $s = Resolve-SwgRef $Schema
    if ($null -eq $s) { return '[object]' }
    $type = @($s.type | Where-Object { $_ -ne 'null' }) | Select-Object -First 1
    switch ($type) {
        'string' { return '[string]' }
        'file' { return '[string]' }
        'integer' { if ($s.format -eq 'int64') { return '[long]' } else { return '[int]' } }
        'number' { return '[double]' }
        'boolean' { return '[switch]' }
        'array' {
            $inner = Get-SwgPsType $s.items
            if ($inner -eq '[switch]') { return '[bool[]]' }
            if ($inner.EndsWith('[]]')) { return '[object[]]' }
            return $inner.Substring(0, $inner.Length - 1) + '[]]'
        }
    }
    '[object]'
}

function Get-SwgEnum {
    param($Schema)
    $s = Resolve-SwgRef $Schema
    if ($null -eq $s) { return $null }
    if ($s.type -eq 'array') { $s = Resolve-SwgRef $s.items }
    if ($null -eq $s -or -not $s.enum) { return $null }
    $values = @($s.enum | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
    if ($values.Count) { return , $values }
    $null
}

function Select-SwgContentType {
    param([string[]]$Types)
    foreach ($pattern in '^application/json', '^text/json', '\+json', 'json', 'x-www-form-urlencoded', 'multipart/form-data') {
        $match = @($Types | Where-Object { $_ -match $pattern }) | Select-Object -First 1
        if ($match) { return $match }
    }
    @($Types)[0]
}

function Get-SwgBodyMode {
    param([string]$ContentType)
    if ($ContentType -match 'json' -or $ContentType -eq '*/*') { return 'json' }
    if ($ContentType -match 'x-www-form-urlencoded') { return 'form' }
    if ($ContentType -match 'multipart') { return 'multipart' }
    if ($ContentType -match '^text/') { return 'text' }
    'binary'
}

function Get-SwgHttpText {
    param([string]$Url)
    $p = @{ Uri = $Url; Method = 'Get'; UseBasicParsing = $true; ErrorAction = 'Stop'; Headers = @{ Accept = 'application/json, text/html;q=0.9, */*;q=0.8' } }
    if ($script:FetchCertificate) { $p.Certificate = $script:FetchCertificate }
    # Jeton réservé au serveur demandé : une page Swagger UI peut citer un document hébergé ailleurs
    if ($script:FetchToken -and ([System.Uri]$Url).GetLeftPart([System.UriPartial]::Authority) -eq ([System.Uri]$Uri).GetLeftPart([System.UriPartial]::Authority)) {
        $p.Headers['Authorization'] = 'Bearer ' + $script:FetchToken
    }
    Get-SwgResponseText (Invoke-SwgWebRequest -Params $p -SkipCertificateCheck:$SkipCertificateCheck)
}

function Get-SwgDocument {
    # Télécharge le document OpenAPI ; pour une page Swagger UI, cherche l'URL du document dans sa configuration.
    param([string]$Url)

    $pageUri = [System.Uri]$Url
    $candidates = New-Object System.Collections.Generic.List[string]
    $fromPage = New-Object System.Collections.Generic.List[string]

    if ($pageUri.AbsolutePath -match '\.json$') {
        $candidates.Add($pageUri.AbsoluteUri)
    }
    else {
        # Dossier de la page : .../swagger/index.html -> .../swagger/ ; .../swagger -> .../swagger/
        $lastSegment = $pageUri.Segments[-1]
        $dir = if ($lastSegment.EndsWith('/')) { $pageUri }
        elseif ($lastSegment.Contains('.')) { New-Object System.Uri($pageUri, '.') }
        else { New-Object System.Uri($pageUri.GetLeftPart([System.UriPartial]::Path) + '/') }

        $texts = @()
        foreach ($page in @($pageUri.AbsoluteUri, (New-Object System.Uri($dir, 'index.js')).AbsoluteUri, (New-Object System.Uri($dir, 'swagger-initializer.js')).AbsoluteUri)) {
            try { $texts += Get-SwgHttpText $page } catch { Write-Verbose "Page $page : $($_.Exception.Message)" }
        }
        # Configuration Swagger UI ("url":"v1/swagger.json" chez Swashbuckle) ; à défaut seulement, toute chaîne
        # *swagger*.json / *openapi*.json des scripts (le swagger-initializer.js livré par défaut cite l'API Petstore)
        $patterns = @(
            '["'']?url["'']?\s*:\s*["'']([^"'']+?\.json[^"'']*)["'']',
            '["'']([^"''\s,=]*(?:swagger|openapi|api-docs)[^"''\s,=]*\.json)["'']'
        )
        # Sources lues dans l'ordre (page, index.js, swagger-initializer.js) : la première qui cite un document l'emporte
        foreach ($pattern in $patterns) {
            foreach ($text in $texts) {
                foreach ($m in [regex]::Matches($text, $pattern)) {
                    $found = (New-Object System.Uri($dir, $m.Groups[1].Value.Replace('\/', '/'))).AbsoluteUri
                    if (-not $fromPage.Contains($found)) { $fromPage.Add($found) }
                }
                if ($fromPage.Count) { break }
            }
            if ($fromPage.Count) { break }
        }
        if ($fromPage.Count -gt 1) {
            Write-Warning "La page déclare plusieurs documents : $($fromPage -join ', '). Utilisation du premier ; passer l'URL du document voulu à -Uri pour en choisir un autre."
        }
        foreach ($f in $fromPage) { $candidates.Add($f) }
        foreach ($rel in 'v1/swagger.json', 'swagger.json', 'openapi.json') { $candidates.Add((New-Object System.Uri($dir, $rel)).AbsoluteUri) }
        foreach ($abs in '/swagger/v1/swagger.json', '/openapi.json', '/swagger.json', '/v3/api-docs') { $candidates.Add((New-Object System.Uri($pageUri, $abs)).AbsoluteUri) }
    }

    $tried = @()
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        $tried += $candidate
        try {
            $text = Get-SwgHttpText $candidate
            $json = $text | ConvertFrom-Json
            if ($json.openapi -or $json.swagger) { return @{ Text = $text; Uri = $candidate } }
        }
        catch { Write-Verbose "$candidate : $($_.Exception.Message)" }
    }
    throw "Aucun document OpenAPI trouvé à partir de $Url. Essayé : $($tried -join ', '). Relancer avec -Verbose pour le détail des erreurs."
}

# =====================================================================================================
# 1. Lecture du document
# =====================================================================================================

$script:FetchCertificate = $null
if ($Certificate) { $script:FetchCertificate = $Certificate }
elseif ($CertificateThumbprint) { $script:FetchCertificate = Find-SwgClientCertificate -Thumbprint $CertificateThumbprint }
elseif ($CertificateSubject) { $script:FetchCertificate = Find-SwgClientCertificate -Subject $CertificateSubject }

foreach ($k in @(if ($TokenParameters) { $TokenParameters.Keys })) {
    if ($k -match 'secret|password|assertion') { throw "-TokenParameters est écrit en clair dans le module : retirer '$k' et le donner à Connect-<Prefix>." }
}
if ($TokenUrl -and $TokenUrl -notmatch '^https?://') { throw "URL du serveur de jetons invalide : '$TokenUrl' (URL absolue http ou https attendue)." }
$useOAuth2 = [bool]($OAuth2 -or $TokenUrl -or $GrantType -or $ClientId -or $Scope -or $TokenParameters -or $ClientSecret -or $AccessToken -or $PSBoundParameters.ContainsKey('ClientAuthentication'))

$script:FetchToken = $null
if ($PSCmdlet.ParameterSetName -eq 'Uri') {
    if ($AccessToken) { $script:FetchToken = ConvertFrom-SwgSecureString $AccessToken }
    elseif ($ClientSecret) {
        if (-not $TokenUrl -or -not $ClientId) { throw "-ClientSecret sert à télécharger un document protégé : il exige -TokenUrl et -ClientId." }
        if ($GrantType -eq 'password' -or $ClientAuthentication -eq 'Certificate') { throw "-ClientSecret suppose l'octroi client_credentials et l'authentification Basic ou Body ; sinon, donner un jeton avec -AccessToken." }
        $script:FetchToken = (Request-SwgToken -SkipCertificateCheck:$SkipCertificateCheck -OAuth @{
                TokenUrl = $TokenUrl; GrantType = 'client_credentials'; ClientId = $ClientId; ClientSecret = $ClientSecret
                Scope = $Scope; ClientAuthentication = $ClientAuthentication; TokenParameters = $TokenParameters
            }).AccessToken
    }
}

$sourceUri = $null
if ($PSCmdlet.ParameterSetName -eq 'Path') {
    $fullPath = (Resolve-Path -LiteralPath $Path).ProviderPath
    $documentText = [System.IO.File]::ReadAllText($fullPath, [System.Text.Encoding]::UTF8)
    $source = $fullPath
}
else {
    $document = Get-SwgDocument -Url $Uri
    $documentText = $document.Text
    $source = $document.Uri
    $sourceUri = [System.Uri]$document.Uri
    Write-Verbose "Document : $source"
}

try { $script:Spec = $documentText | ConvertFrom-Json }
catch { throw "Le document n'est pas du JSON valide (le YAML n'est pas pris en charge) : $($_.Exception.Message)" }
$Spec = $script:Spec

$isV2 = [string]$Spec.swagger -like '2*'
if (-not $isV2 -and -not ([string]$Spec.openapi -like '3*')) {
    throw "Format non reconnu : ni 'openapi: 3.x' ni 'swagger: 2.0'."
}
if (-not $Spec.paths) { throw "Le document ne déclare aucune route (paths)." }

# =====================================================================================================
# 2. Nom du module, préfixe, URL de base
# =====================================================================================================

if (-not $ModuleName) {
    if ($sourceUri) { $ModuleName = ConvertTo-SwgPascal ($sourceUri.Host.Split('.')[0]) }
    else { $ModuleName = ConvertTo-SwgPascal ([System.IO.Path]::GetFileNameWithoutExtension($Path)) }
}
if ($ModuleName -notmatch '^[A-Za-z][A-Za-z0-9._-]*$') { throw "Nom de module invalide : '$ModuleName'." }
if (-not $Prefix) { $Prefix = ConvertTo-SwgPascal $ModuleName }
if ($Prefix -notmatch '^[A-Za-z][A-Za-z0-9]*$') { throw "Préfixe invalide : '$Prefix' (lettres et chiffres uniquement)." }

if (-not $BaseUri) {
    # Racine de l'application : l'URL du document sans la partie /swagger/... (cas d'une application IIS dans un sous-dossier)
    $appRoot = $null
    if ($sourceUri) {
        $sourcePath = $sourceUri.AbsolutePath
        $index = $sourcePath.IndexOf('/swagger/', [System.StringComparison]::OrdinalIgnoreCase)
        $appRoot = $sourceUri.GetLeftPart([System.UriPartial]::Authority) + $(if ($index -gt 0) { $sourcePath.Substring(0, $index) } else { '' })
    }

    if (-not $isV2 -and $Spec.servers) {
        $server = @($Spec.servers)[0]
        $serverUrl = [string]$server.url
        if ($server.variables) {
            foreach ($v in $server.variables.PSObject.Properties) { $serverUrl = $serverUrl.Replace('{' + $v.Name + '}', [string]$v.Value.default) }
        }
        if ($serverUrl -match '^https?://') { $BaseUri = $serverUrl }
        elseif ($appRoot) { $BaseUri = $appRoot.TrimEnd('/') + '/' + $serverUrl.TrimStart('/') }
    }
    elseif ($isV2 -and ($Spec.host -or $appRoot)) {
        if ($Spec.host) {
            $scheme = if ($Spec.schemes) { @($Spec.schemes)[0] } elseif ($sourceUri) { $sourceUri.Scheme } else { 'https' }
            $BaseUri = "${scheme}://$($Spec.host)" + [string]$Spec.basePath
        }
        else { $BaseUri = $appRoot.TrimEnd('/') + [string]$Spec.basePath }
    }
    if (-not $BaseUri -and $appRoot) { $BaseUri = $appRoot }
}
if ($BaseUri) { $BaseUri = $BaseUri.TrimEnd('/') }
else { Write-Warning "URL de base inconnue : il faudra la donner à Connect-$Prefix -BaseUri (ou relancer avec -BaseUri)." }

# OAuth2 : flux déclarés par le document, noms ramenés à ceux d'OpenAPI 3
$declaredFlows = @()
$declaresBearer = $false
$securitySchemes = $(if ($isV2) { $Spec.securityDefinitions } elseif ($Spec.components) { $Spec.components.securitySchemes })
foreach ($property in @(if ($securitySchemes) { $securitySchemes.PSObject.Properties })) {
    $scheme = Resolve-SwgRef $property.Value
    if ($null -eq $scheme) { continue }
    if ($scheme.type -eq 'openIdConnect' -or ($scheme.type -eq 'http' -and $scheme.scheme -eq 'bearer')) { $declaresBearer = $true }
    if ($scheme.type -ne 'oauth2') { continue }
    $declaresBearer = $true
    if ($isV2) {
        $flowName = switch ($scheme.flow) { 'application' { 'clientCredentials' } 'accessCode' { 'authorizationCode' } default { $scheme.flow } }
        $flows = @(@{ Name = $flowName; Value = $scheme })
    }
    else { $flows = @(if ($scheme.flows) { $scheme.flows.PSObject.Properties | ForEach-Object { @{ Name = $_.Name; Value = $_.Value } } }) }
    foreach ($flow in $flows) {
        $declaredFlows += [pscustomobject]@{
            Name     = $flow.Name
            TokenUrl = [string]$flow.Value.tokenUrl
            Scopes   = @(if ($flow.Value.scopes) { $flow.Value.scopes.PSObject.Properties | ForEach-Object { $_.Name } })
        }
    }
}

if ($useOAuth2) {
    $flowGrants = [ordered]@{ clientCredentials = 'client_credentials'; password = 'password' }
    $flow = $null
    foreach ($name in $flowGrants.Keys) {
        if (-not $flow -and (-not $GrantType -or $GrantType -eq $flowGrants[$name])) {
            $flow = $declaredFlows | Where-Object { $_.Name -eq $name } | Select-Object -First 1
        }
    }
    if (-not $GrantType) { $GrantType = $(if ($flow) { $flowGrants[$flow.Name] } else { 'client_credentials' }) }
    # Le serveur de jetons d'un autre flux (authorizationCode) est en général le même
    if (-not $flow -or -not $flow.TokenUrl) { $flow = $declaredFlows | Where-Object { $_.TokenUrl } | Select-Object -First 1 }

    if (-not $TokenUrl -and $flow -and $flow.TokenUrl) {
        if ($flow.TokenUrl -match '^https?://') { $TokenUrl = $flow.TokenUrl }
        elseif ($BaseUri) { $TokenUrl = (New-Object System.Uri -ArgumentList ([System.Uri]"$BaseUri/"), $flow.TokenUrl).AbsoluteUri }
    }
    if (-not $TokenUrl) { Write-Warning "URL du serveur de jetons absente du document : il faudra la donner à Connect-$Prefix -TokenUrl (ou relancer avec -TokenUrl)." }
    if (-not $Scope -and $flow -and $flow.Scopes.Count) { Write-Warning "Aucun scope ne sera demandé. Scopes déclarés par le document : $($flow.Scopes -join ', ') (à choisir avec -Scope)." }
}
elseif ($declaresBearer) {
    Write-Warning "Le document déclare une authentification OAuth2 / bearer token : relancer avec -OAuth2 si l'API l'exige."
}

# =====================================================================================================
# 3. Modèle des opérations
# =====================================================================================================

$approvedVerbs = @{}
foreach ($v in (Get-Verb)) { $approvedVerbs[$v.Verb] = $v.Verb }
$verbAliases = @{
    list = 'Get'; fetch = 'Get'; retrieve = 'Get'; query = 'Search'
    create = 'New'; post = 'New'; insert = 'Add'
    put = 'Set'; change = 'Set'; modify = 'Set'; patch = 'Update'
    delete = 'Remove'; del = 'Remove'; destroy = 'Remove'; purge = 'Remove'
    execute = 'Invoke'; exec = 'Invoke'; run = 'Invoke'; trigger = 'Invoke'; call = 'Invoke'
    check = 'Test'; validate = 'Test'; verify = 'Test'; exists = 'Test'
    launch = 'Start'; cancel = 'Stop'; abort = 'Stop'; terminate = 'Stop'; kill = 'Stop'
    upload = 'Send'; download = 'Save'
}
$methodVerbs = @{ get = 'Get'; post = 'New'; put = 'Set'; patch = 'Update'; delete = 'Remove'; head = 'Test'; options = 'Get' }

function Get-SwgVerb {
    param([string]$Word)
    if (-not $Word) { return $null }
    $w = $Word.ToLowerInvariant()
    if ($verbAliases.ContainsKey($w)) { return $verbAliases[$w] }
    if ($approvedVerbs.ContainsKey($w)) { return $approvedVerbs[$w] }
    $null
}

function Get-SwgFunctionName {
    # Nom Verbe-<Prefix>Nom : d'après l'operationId s'il existe, sinon d'après la méthode et la route.
    param([string]$Method, [string]$Route, [string]$OperationId)

    $verb = $null
    $nounWords = @()
    if ($OperationId) {
        # NSwag : "Users_GetById" -> partie principale "GetById", ressource "Users"
        $left = ''
        $main = $OperationId
        $underscore = $OperationId.LastIndexOf('_')
        if ($underscore -gt 0) { $left = $OperationId.Substring(0, $underscore); $main = $OperationId.Substring($underscore + 1) }
        $words = Split-SwgWords $main
        if ($words.Count -and (Get-SwgVerb $words[0])) {
            $verb = Get-SwgVerb $words[0]
            $nounWords = @($words | Select-Object -Skip 1)
        }
        else { $nounWords = $words }
        if (-not $nounWords.Count -and $left) { $nounWords = Split-SwgWords $left }
    }

    if (-not $nounWords.Count) {
        $segments = @($Route.Split('/') | Where-Object { $_ })
        while ($segments.Count -and ($segments[0] -eq 'api' -or $segments[0] -match '^v\d+(\.\d+)?$')) { $segments = @($segments | Select-Object -Skip 1) }
        $static = @($segments | Where-Object { $_ -notmatch '^\{.*\}$' })
        # Route d'action : POST /users/{id}/unlock -> Unlock-XUsers
        if (-not $verb -and $static.Count -gt 1 -and $segments[-1] -notmatch '^\{' -and (Get-SwgVerb $static[-1])) {
            $verb = Get-SwgVerb $static[-1]
            $static = @($static | Select-Object -First ($static.Count - 1))
        }
        $nounWords = @($static | ForEach-Object { Split-SwgWords $_ })
    }

    if (-not $verb) { $verb = $methodVerbs[$Method] }
    $noun = ($nounWords | ForEach-Object { ConvertTo-SwgPascal $_ }) -join ''
    if (-not $noun) { $noun = 'Root' }
    "$verb-$Prefix$noun"
}

$reservedParameters = @{}
foreach ($n in 'Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction', 'ProgressAction', 'ErrorVariable',
    'WarningVariable', 'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable', 'WhatIf', 'Confirm',
    'Body', 'InFile', 'OutFile') { $reservedParameters[$n] = $true }

$operations = New-Object System.Collections.Generic.List[object]
$rootConsumes = @($Spec.consumes)
$rootProduces = @($Spec.produces)

foreach ($pathProperty in $Spec.paths.PSObject.Properties) {
    $route = $pathProperty.Name
    $pathItem = Resolve-SwgRef $pathProperty.Value
    if ($null -eq $pathItem) { continue }

    foreach ($method in 'get', 'put', 'post', 'delete', 'patch', 'head', 'options') {
        $opProperty = $pathItem.PSObject.Properties[$method]
        if (-not $opProperty) { continue }
        $op = $opProperty.Value

        # Paramètres de la route puis de l'opération (cette dernière l'emporte)
        $rawParameters = [ordered]@{}
        foreach ($p in (@($pathItem.parameters) + @($op.parameters))) {
            $r = Resolve-SwgRef $p
            if ($null -eq $r -or -not $r.name) { continue }
            $rawParameters["$($r.in)|$($r.name)"] = $r
        }

        $model = [pscustomobject]@{
            Method          = $method.ToUpperInvariant()
            Route           = $route
            OperationId     = [string]$op.operationId
            Summary         = [string]$op.summary
            Description     = [string]$op.description
            Deprecated      = [bool]$op.deprecated
            Params          = New-Object System.Collections.Generic.List[object]
            HasBody         = $false
            BodyMode        = 'none'
            ContentType     = ''
            BodyRequired    = $false
            BodyDescription = ''
            HasOutFile      = $false
            Name            = ''
        }
        $usedNames = @{}

        $addParam = {
            param([string]$Original, [string]$In, $Schema, [bool]$Mandatory, [string]$Description, [bool]$Required)
            $psName = ConvertTo-SwgPascal $Original
            if (-not $psName) { $psName = 'Param' }
            if ($reservedParameters.ContainsKey($psName) -or $usedNames.ContainsKey($psName)) {
                $psName = (ConvertTo-SwgPascal $(if ($In -eq 'file') { 'body' } else { $In })) + $psName
            }
            $suffix = 2
            $baseName = $psName
            while ($usedNames.ContainsKey($psName)) { $psName = "$baseName$suffix"; $suffix++ }
            $usedNames[$psName] = $true

            $type = Get-SwgPsType $Schema
            if ($In -eq 'file') { $type = '[string[]]' }
            $model.Params.Add([pscustomobject]@{
                    PsName      = $psName
                    Original    = $Original
                    In          = $In
                    Type        = $type
                    Enum        = $(if ($type -ne '[switch]') { Get-SwgEnum $Schema })
                    Mandatory   = $Mandatory
                    Required    = $Required
                    Description = $Description
                    # Nom d'origine avec caractères spéciaux ("user-id", "$filter") : gardé comme alias
                    Alias       = $(if ($Original -notmatch '^[A-Za-z][A-Za-z0-9]*$') { $Original })
                })
        }

        $bodySchema = $null
        $formParameters = @()
        foreach ($r in $rawParameters.Values) {
            switch ($r.in) {
                { $_ -in 'path', 'query', 'header' } {
                    $schema = $(if ($isV2) { $r } else { $r.schema })
                    $mandatory = ($r.in -eq 'path') -or [bool]$r.required
                    & $addParam $r.name $r.in $schema $mandatory ([string]$r.description) $mandatory
                }
                'body' {
                    $bodySchema = $r.schema
                    $model.BodyRequired = [bool]$r.required
                    $model.BodyDescription = [string]$r.description
                    $types = @($op.consumes) + $rootConsumes | Where-Object { $_ }
                    $model.ContentType = $(if ($types) { Select-SwgContentType $types } else { 'application/json' })
                }
                'formData' { $formParameters += $r }
                default { Write-Verbose "$($method.ToUpperInvariant()) $route : paramètre '$($r.name)' ($($r.in)) ignoré." }
            }
        }

        if (-not $isV2 -and $op.requestBody) {
            $requestBody = Resolve-SwgRef $op.requestBody
            $model.BodyRequired = [bool]$requestBody.required
            $model.BodyDescription = [string]$requestBody.description
            if ($requestBody.content) {
                $types = @($requestBody.content.PSObject.Properties | ForEach-Object { $_.Name })
                $model.ContentType = Select-SwgContentType $types
                $bodySchema = $requestBody.content.PSObject.Properties[$model.ContentType].Value.schema
            }
            else { $model.ContentType = 'application/json' }
        }

        if ($formParameters.Count) {
            $types = @($op.consumes) + $rootConsumes | Where-Object { $_ }
            $hasFile = @($formParameters | Where-Object { $_.type -eq 'file' }).Count -gt 0
            $model.ContentType = $(if ($hasFile -or ($types -match 'multipart')) { 'multipart/form-data' } else { 'application/x-www-form-urlencoded' })
            $model.HasBody = $true
            $model.BodyMode = Get-SwgBodyMode $model.ContentType
            foreach ($f in $formParameters) {
                $in = $(if ($f.type -eq 'file') { 'file' } else { 'body' })
                & $addParam $f.name $in $f $false ([string]$f.description) ([bool]$f.required)
            }
        }
        elseif ($model.ContentType) {
            $model.HasBody = $true
            $model.BodyMode = Get-SwgBodyMode $model.ContentType
            if ($model.ContentType -match '\*') { $model.ContentType = $(if ($model.BodyMode -eq 'json') { 'application/json' } else { '' }) }
            if ($model.BodyMode -in 'json', 'form', 'multipart') {
                $info = Get-SwgSchemaInfo $bodySchema
                foreach ($name in $info.Properties.Keys) {
                    $propSchema = Resolve-SwgRef $info.Properties[$name]
                    if ($propSchema -and $propSchema.readOnly) { continue }
                    $in = $(if ($model.BodyMode -eq 'multipart' -and $propSchema -and $propSchema.format -eq 'binary') { 'file' } else { 'body' })
                    & $addParam $name $in $info.Properties[$name] $false ([string]$propSchema.description) ($info.Required -contains $name)
                }
            }
        }

        # Réponse binaire (fichier) : paramètre -OutFile
        $responseTypes = @()
        if ($isV2) { $responseTypes = @($op.produces) + $rootProduces | Where-Object { $_ } }
        elseif ($op.responses) {
            foreach ($resp in $op.responses.PSObject.Properties) {
                if ($resp.Name -notmatch '^2') { continue }
                $content = (Resolve-SwgRef $resp.Value).content
                if ($content) { $responseTypes += @($content.PSObject.Properties | ForEach-Object { $_.Name }) }
            }
        }
        $model.HasOutFile = @($responseTypes | Where-Object { $_ -notmatch 'json|^text/|xml|\*/\*' }).Count -gt 0

        $key = "$($model.Method) $route"
        if ($OperationNames -and $OperationNames.ContainsKey($key)) { $model.Name = $OperationNames[$key] }
        elseif ($OperationNames -and $model.OperationId -and $OperationNames.ContainsKey($model.OperationId)) { $model.Name = $OperationNames[$model.OperationId] }
        else { $model.Name = Get-SwgFunctionName -Method $method -Route $route -OperationId $model.OperationId }
        $model | Add-Member -NotePropertyName BaseName -NotePropertyValue $model.Name
        $model | Add-Member -NotePropertyName Forced -NotePropertyValue ($model.Name -ne (Get-SwgFunctionName -Method $method -Route $route -OperationId $model.OperationId))

        $operations.Add($model)
    }
}

if ($operations.Count -eq 0) { throw "Aucune opération trouvée dans le document." }

# Noms en double : GET /users et GET /users/{id} -> Get-XUsers et Get-XUsersById, puis suffixe numérique si besoin
foreach ($group in ($operations | Where-Object { -not $_.Forced } | Group-Object BaseName | Where-Object { $_.Count -gt 1 })) {
    foreach ($op in $group.Group) {
        $pathParams = @($op.Params | Where-Object { $_.In -eq 'path' } | ForEach-Object { $_.PsName })
        if ($pathParams.Count) { $op.Name = $op.BaseName + 'By' + ($pathParams -join 'And') }
    }
}
$usedFunctions = @{}
foreach ($n in "Connect-$Prefix", "Disconnect-$Prefix", "Get-${Prefix}Connection", "Get-${Prefix}LastResponse", "Get-${Prefix}Operation", "Invoke-${Prefix}Api") { $usedFunctions[$n] = $true }
foreach ($op in $operations) {
    $name = $op.Name
    $i = 2
    while ($usedFunctions.ContainsKey($name)) { $name = "$($op.Name)$i"; $i++ }
    $op.Name = $name
    $usedFunctions[$name] = $true
}

# =====================================================================================================
# 4. Écriture du code des fonctions
# =====================================================================================================

$nl = "`r`n"

function New-SwgFunctionCode {
    param($Op)
    $sb = New-Object System.Text.StringBuilder
    $line = { param([string]$Text) [void]$sb.Append($Text + $nl) }

    $synopsis = $(if ($Op.Summary) { $Op.Summary } elseif ($Op.Description) { ($Op.Description -split "`n")[0] } else { "$($Op.Method) $($Op.Route)" })
    & $line "function $($Op.Name) {"
    & $line '<#'
    & $line '.SYNOPSIS'
    & $line (Format-SwgHelp $synopsis)
    & $line '.DESCRIPTION'
    if ($Op.Description -and $Op.Description -ne $synopsis) { & $line (Format-SwgHelp $Op.Description); & $line '' }
    if ($Op.Deprecated) { & $line 'OBSOLÈTE : cette opération est marquée deprecated par l''API.'; & $line '' }
    & $line "$($Op.Method) $($Op.Route)$(if ($Op.OperationId) { "  (operationId : $($Op.OperationId))" })"
    foreach ($p in $Op.Params) {
        & $line ".PARAMETER $($p.PsName)"
        $where = switch ($p.In) { 'path' { 'chemin' } 'query' { 'requête' } 'header' { 'en-tête' } 'body' { 'corps' } 'file' { 'corps, fichier(s) à envoyer' } }
        $text = $(if ($p.Description) { Format-SwgHelp $p.Description } else { $p.Original })
        & $line "$text$nl[$where : $($p.Original)$(if ($p.Required) { ', obligatoire' })]"
    }
    if ($Op.HasBody -and $Op.BodyMode -ne 'binary') {
        & $line '.PARAMETER Body'
        $desc = $(if ($Op.BodyDescription) { (Format-SwgHelp $Op.BodyDescription) + $nl } else { '' })
        & $line "$($desc)Corps complet de la requête ($($Op.ContentType)) : hashtable, objet ou chaîne JSON. Les paramètres de corps ci-dessus le complètent ou le remplacent champ par champ."
    }
    if ($Op.BodyMode -eq 'binary') {
        & $line '.PARAMETER InFile'
        & $line "Fichier envoyé comme corps de la requête ($($Op.ContentType))."
    }
    if ($Op.HasOutFile) {
        & $line '.PARAMETER OutFile'
        & $line 'Fichier dans lequel écrire la réponse.'
    }
    $exampleParams = @($Op.Params | Where-Object { $_.Mandatory } | ForEach-Object { "-$($_.PsName) <$($_.Original)>" })
    & $line '.EXAMPLE'
    & $line ("$($Op.Name) $($exampleParams -join ' ')").Trim()
    & $line '#>'

    $isRead = $Op.Method -in 'GET', 'HEAD', 'OPTIONS'
    if ($isRead) { & $line '    [CmdletBinding()]' }
    else { & $line "    [CmdletBinding(SupportsShouldProcess = `$true, ConfirmImpact = '$(if ($Op.Method -eq 'DELETE') { 'High' } else { 'Medium' })')]" }

    $entries = New-Object System.Collections.Generic.List[string]
    $position = 0
    foreach ($p in $Op.Params) {
        $lines = @()
        $attributes = @()
        if ($p.Mandatory) { $attributes += 'Mandatory = $true' }
        if ($p.In -eq 'path') { $attributes += "Position = $position"; $attributes += 'ValueFromPipelineByPropertyName = $true'; $position++ }
        if ($attributes.Count) { $lines += "        [Parameter($($attributes -join ', '))]" }
        if ($p.Alias) { $lines += "        [Alias($(ConvertTo-SwgLiteral $p.Alias))]" }
        if ($p.Enum) { $lines += "        [ValidateSet($((@($p.Enum) | ForEach-Object { ConvertTo-SwgLiteral $_ }) -join ', '))]" }
        $lines += "        $($p.Type)"
        $lines += "        `$$($p.PsName)"
        $entries.Add($lines -join $nl)
    }
    if ($Op.HasBody -and $Op.BodyMode -ne 'binary') { $entries.Add("        [object]$nl        `$Body") }
    if ($Op.BodyMode -eq 'binary') { $entries.Add("        [Parameter(Mandatory = `$$($Op.BodyRequired))]$nl        [string]$nl        `$InFile") }
    if ($Op.HasOutFile) { $entries.Add("        [string]$nl        `$OutFile") }

    & $line '    param('
    if ($entries.Count) { & $line ($entries -join ",$nl$nl") }
    & $line '    )'
    & $line ''
    & $line '    process {'
    if ($Op.Deprecated) { & $line "        Write-Warning $(ConvertTo-SwgLiteral "$($Op.Name) : opération obsolète (deprecated).")" }
    $paramMap = @($Op.Params | ForEach-Object { "                $(ConvertTo-SwgLiteral $_.PsName) = @($(ConvertTo-SwgLiteral $_.In), $(ConvertTo-SwgLiteral $_.Original))" })
    & $line '        $operation = @{'
    & $line "            Method      = $(ConvertTo-SwgLiteral $Op.Method)"
    & $line "            Path        = $(ConvertTo-SwgLiteral $Op.Route)"
    & $line "            BodyMode    = $(ConvertTo-SwgLiteral $(if ($Op.BodyMode -eq 'none') { 'json' } else { $Op.BodyMode }))"
    & $line "            ContentType = $(ConvertTo-SwgLiteral $Op.ContentType)"
    if ($paramMap.Count) {
        & $line '            Params      = @{'
        & $line ($paramMap -join $nl)
        & $line '            }'
    }
    else { & $line '            Params      = @{}' }
    & $line '        }'
    if ($isRead) {
        & $line '        Invoke-SwgOperation -Operation $operation -BoundParameters $PSBoundParameters'
    }
    else {
        & $line "        if (`$PSCmdlet.ShouldProcess($(ConvertTo-SwgLiteral "$($Op.Method) $($Op.Route)"))) {"
        & $line '            Invoke-SwgOperation -Operation $operation -BoundParameters $PSBoundParameters'
        & $line '        }'
    }
    & $line '    }'
    & $line '}'
    $sb.ToString()
}

$operationsTable = @($operations | ForEach-Object {
        "    [pscustomobject]@{ Name = $(ConvertTo-SwgLiteral $_.Name); Method = $(ConvertTo-SwgLiteral $_.Method); Path = $(ConvertTo-SwgLiteral $_.Route); Summary = $(ConvertTo-SwgLiteral (($_.Summary -replace '\s+', ' ').Trim())) }"
    }) -join $nl

$runtime = $SwgRuntime.Replace('__PREFIX_LITERAL__', (ConvertTo-SwgLiteral $Prefix)).
Replace('__BASEURI_HELP__', $(if ($BaseUri) { $BaseUri } else { '(aucune, à préciser)' })).
Replace('__BASEURI__', (ConvertTo-SwgLiteral $BaseUri)).
Replace('__OAUTH2_HELP__', $(if ($useOAuth2) { 'activé' } else { 'désactivé' })).
Replace('__OAUTH2__', $(if ($useOAuth2) { '$true' } else { '$false' })).
Replace('__TOKENURL_HELP__', $(if ($TokenUrl) { $TokenUrl } else { '(aucune)' })).
Replace('__TOKENURL__', (ConvertTo-SwgLiteral $TokenUrl)).
Replace('__GRANTTYPE__', (ConvertTo-SwgLiteral $(if ($GrantType) { $GrantType } else { 'client_credentials' }))).
Replace('__CLIENTID__', (ConvertTo-SwgLiteral $ClientId)).
Replace('__SCOPE__', "@($((@($Scope | Where-Object { $_ }) | ForEach-Object { ConvertTo-SwgLiteral $_ }) -join ', '))").
Replace('__CLIENTAUTH__', (ConvertTo-SwgLiteral $ClientAuthentication)).
Replace('__TOKENPARAMETERS__', "@{ $((@(if ($TokenParameters) { $TokenParameters.Keys }) | ForEach-Object { "$(ConvertTo-SwgLiteral $_) = $(ConvertTo-SwgLiteral (Format-SwgValue $TokenParameters[$_]))" }) -join '; ') }").
Replace('__CERTSUBJECT__', (ConvertTo-SwgLiteral $(if (-not $CertificateThumbprint -and -not $Certificate) { $CertificateSubject } else { '' }))).
Replace('__CERTTHUMBPRINT__', (ConvertTo-SwgLiteral $(if ($CertificateThumbprint) { $CertificateThumbprint } elseif ($Certificate) { $Certificate.Thumbprint } else { '' }))).
Replace('__PREFIX__', $Prefix)

$title = [string]$Spec.info.title
$apiVersion = [string]$Spec.info.version
$publicFunctions = @("Connect-$Prefix", "Disconnect-$Prefix", "Get-${Prefix}Connection", "Get-${Prefix}LastResponse", "Get-${Prefix}Operation", "Invoke-${Prefix}Api") + @($operations | ForEach-Object { $_.Name })

$psm1 = New-Object System.Text.StringBuilder
[void]$psm1.Append("# Module $ModuleName : client PowerShell (5.1 et 7) de l'API « $title » $apiVersion.$nl")
[void]$psm1.Append("# Généré par Module_Generator.ps1 le $(Get-Date -Format 'yyyy-MM-dd HH:mm') depuis $source$nl")
[void]$psm1.Append("# Ne pas modifier à la main : regénérer le module quand l'API change.$nl$nl")
[void]$psm1.Append($SwgHelpers.Trim() + $nl + $nl)
[void]$psm1.Append($runtime.Trim() + $nl + $nl)
[void]$psm1.Append("`$script:Operations = @($nl$operationsTable$nl)$nl$nl")
[void]$psm1.Append("# ---------------------------------------------------------------------------------------------$nl")
[void]$psm1.Append("# Opérations de l'API$nl")
[void]$psm1.Append("# ---------------------------------------------------------------------------------------------$nl$nl")
foreach ($op in $operations) { [void]$psm1.Append((New-SwgFunctionCode $op) + $nl) }
[void]$psm1.Append("Export-ModuleMember -Function @($nl$((@($publicFunctions | ForEach-Object { '    ' + (ConvertTo-SwgLiteral $_) }) -join ",$nl"))$nl)$nl")

$description = "Client PowerShell de l'API $title $apiVersion (généré depuis $source)."
$psd1 = @"
@{
    RootModule           = '$ModuleName.psm1'
    ModuleVersion        = '$ModuleVersion'
    GUID                 = '$([guid]::NewGuid())'
    Author               = 'Module_Generator.ps1'
    Description          = $(ConvertTo-SwgLiteral $description)
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @(
$((@($publicFunctions | ForEach-Object { '        ' + (ConvertTo-SwgLiteral $_) }) -join ",$nl"))
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            Tags = @('OpenAPI', 'Swagger', 'REST')
        }
    }
}
"@

# =====================================================================================================
# 5. Fichiers (UTF-8 avec BOM : sans BOM, Windows PowerShell 5.1 lit les accents en ANSI)
# =====================================================================================================

$moduleDir = Join-Path (Resolve-Path -LiteralPath $OutputPath).ProviderPath $ModuleName
if (Test-Path -LiteralPath $moduleDir) {
    if (-not $Force) { throw "Le dossier $moduleDir existe déjà : ajouter -Force pour le remplacer." }
}
else { [void](New-Item -ItemType Directory -Path $moduleDir) }

$utf8Bom = New-Object System.Text.UTF8Encoding $true
$psm1Path = Join-Path $moduleDir "$ModuleName.psm1"
$psd1Path = Join-Path $moduleDir "$ModuleName.psd1"
[System.IO.File]::WriteAllText($psm1Path, $psm1.ToString(), $utf8Bom)
[System.IO.File]::WriteAllText($psd1Path, $psd1, $utf8Bom)

# Contrôle : le module généré doit être du PowerShell valide
$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($psm1Path, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors) {
    throw "Le module généré contient des erreurs de syntaxe ($psm1Path) : $(($parseErrors | Select-Object -First 5 | ForEach-Object { "ligne $($_.Extent.StartLineNumber) : $($_.Message)" }) -join ' ; ')"
}

Write-Host "Module $ModuleName généré : $moduleDir ($($operations.Count) opérations, URL de base : $(if ($BaseUri) { $BaseUri } else { 'à préciser' }))."
$operations | Select-Object Name, Method, Route | Format-Table -AutoSize | Out-Host
$connectHint = "Connect-$Prefix"
if ($useOAuth2) {
    Write-Host "OAuth2 : $GrantType, serveur de jetons : $(if ($TokenUrl) { $TokenUrl } else { 'à préciser' }), client : $(if ($ClientId) { $ClientId } else { 'à préciser' }), authentification $ClientAuthentication."
    if (-not $TokenUrl) { $connectHint += ' -TokenUrl <url>' }
    if (-not $ClientId) { $connectHint += ' -ClientId <id>' }
    if ($ClientAuthentication -ne 'Certificate') { $connectHint += " -ClientSecret (Read-Host 'Secret' -AsSecureString)" }
    if ($GrantType -eq 'password') { $connectHint += ' -Credential (Get-Credential)' }
}
Write-Host "Import-Module '$moduleDir' -Force ; $connectHint ; Get-${Prefix}Operation"
