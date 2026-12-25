<#
.SYNOPSIS
  CHECK d'une identité : compare Opal (référentiel RH, RestHeart) avec AD Netinfra, AD Collab (Mercury) et Azure.
  Ne modifie rien. Écrit un seul objet JSON sur la sortie standard (aucun Write-Host / -Verbose).

  Sources (API testées) :
    Opal        : dwa-restheart  /db/global/i_identity_etl?filter={"userid":"<id>"}   (Basic + certificat)
    AD Netinfra : dwa-adquery    /api/v1/users/<id>                                    (certificat)
    AD Collab   : dwa-adquery    /api/v1/msgp/mailbox?samaccountname=<id>  → objet mercury.intra
    Azure       : dwa-apia       /graphapiv2/User/<id>?full=false

  Règles :
    AD Netinfra : givenName, sn, initials (Opal discriminant), displayName (composé),
                  department (Opal OU name = dernier uo_name_N), co (Opal country)
    AD Collab   : displayName (= displayName attendu dans AD Netinfra)
                  primary SMTP (= mail de AD Netinfra), statut INTERNAL/EXTERNAL
    Azure       : statut INTERNAL/EXTERNAL, Opal loop

  Un attribut absent de la réponse d'une API est signalé "NotReturned" (et non "Different") :
  on ne propose pas de mise à jour sur une valeur qu'on n'a pas pu lire.

  Secret Opal : variables PSO_SECRET_PROD_RESTHEART_RO_USERNAME / _PASSWORD, injectées par le Worker
  depuis Vault (Scripts:Secrets → "*": ["prod"]). Jamais de mot de passe en clair ici.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$EmployeeId)

$ErrorActionPreference = 'Stop'
# Pas de console dans l'ISE ni dans certains processus hôtes : "The handle is invalid" → on ignore
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
$OutputEncoding = [Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---------- Configuration ----------
$Api = @{
    Opal       = 'https://dwa-restheart.group.echonet/db/global/i_identity_etl?filter={0}'
    AdNetinfra = 'https://dwa-adquery.group.echonet/api/v1/users/{0}'
    AdCollab   = 'https://dwa-adquery.group.echonet/api/v1/msgp/mailbox?samaccountname={0}'
    Azure      = 'https://dwa-apia.group.echonet/graphapiv2/User/{0}?full=false'
}
$CertificateSubject = 'dwa-api, OU=Applications, O=Group'

# À CONFIRMER : propriétés pas encore vues dans les réponses
$OpalDiscriminantProperty = 'discriminant'   # hr_info.discri… (coupé sur la capture)
$AzureStatutProperty      = $null            # $null = déduit du domaine du mail (voir Get-StatutFromMail)
$AzureOpalLoopProperty    = 'opalLoop'       # pas renvoyé avec full=false → NotReturned tant que non trouvé

# ---------- Règles métier ----------
function New-DisplayName($hr) {
    # Format observé (Opal hr_info.displayname, Netinfra, Azure) : "DADON Steeve"
    $parts = @((Normalize $hr.lastname), (Normalize $hr.firstname)) | Where-Object { $_ }
    if ($parts.Count -gt 0) { $parts[0] = $parts[0].ToUpper() }
    $dn = $parts -join ' '
    $disc = Normalize (Get-Prop $hr $OpalDiscriminantProperty)
    if ($disc) { $dn += " $disc" }   # À CONFIRMER : place/format du discriminant dans le displayName
    $dn
}

function Get-OpalOuName($hr) {
    # OU name = niveau le plus bas renseigné (uo_name_6 = "TW23 - AI & AUTOMATION" sur l'exemple)
    for ($i = 10; $i -ge 1; $i--) {
        $v = Normalize (Get-Prop $hr "uo_name_$i")
        if ($v) { return $v }
    }
    $null
}

function Get-OpalStatut($hr) {
    # person_status_lbl : "EXTERNAL ASSISTANT", …
    $lbl = Normalize $hr.person_status_lbl
    if (-not $lbl) { return $null }
    if ($lbl -match 'EXTERN') { 'EXTERNAL' } else { 'INTERNAL' }
}

function Get-StatutFromMail([string]$mail) {
    # Heuristique : les externes ont une adresse @externe.bnpparibas.com
    if ([string]::IsNullOrWhiteSpace($mail)) { return $null }
    if ($mail -match '@externe\.') { 'EXTERNAL' } else { 'INTERNAL' }
}

# ---------- Utilitaires ----------
function Get-ApiCertificate {
    $cert = Get-ChildItem Cert:\LocalMachine\My |
        Where-Object { $_.HasPrivateKey -and $_.Subject -match [regex]::Escape($CertificateSubject) -and $_.NotAfter -gt (Get-Date) } |
        Sort-Object NotAfter | Select-Object -Last 1
    if (-not $cert) { throw "Certificat '$CertificateSubject' introuvable (ou sans clé privée) dans LocalMachine\My." }
    $cert
}

function Invoke-Api([string]$Uri, [hashtable]$Headers = @{}) {
    try {
        $r = Invoke-RestMethod -Uri $Uri -Method Get -Certificate $script:Certificate -Headers $Headers
    }
    catch {
        $resp = $_.Exception.Response
        if ($resp -and [int]$resp.StatusCode -eq 404) { return $null }
        if ($resp) { throw "$Uri -> HTTP $([int]$resp.StatusCode) $($resp.StatusDescription)" }
        throw "$Uri -> $($_.Exception.Message)"
    }
    # Les API renvoient soit un objet, soit un tableau : on garde le premier élément
    @($r) | Where-Object { $null -ne $_ } | Select-Object -First 1
}

function Get-Prop($obj, [string]$name) {
    if ($null -eq $obj -or -not $name) { return $null }
    $p = $obj.PSObject.Properties[$name]
    if ($p) { $p.Value } else { $null }
}

function Test-Prop($obj, [string]$name) {
    [bool]($obj -and $name -and $obj.PSObject.Properties[$name])
}

function Normalize($s) {
    if ($null -eq $s) { return $null }
    $s = [string]$s
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    (($s.Trim() -split '\s+') -join ' ').Normalize([Text.NormalizationForm]::FormC)
}

function Get-PrimarySmtp($user) {
    # proxyAddresses : l'adresse principale est celle préfixée "SMTP:" en majuscules
    $primary = @(Get-Prop $user 'proxyAddresses') | Where-Object { $_ -cmatch '^SMTP:' } | Select-Object -First 1
    if ($primary) { return $primary.Substring(5) }
    Get-Prop $user 'mail'
}

function Compare-Field {
    param(
        [string]$Field, [string]$Source,
        $Expected,
        $Current,
        $Object, [string]$Property,      # lecture directe : propriété absente → NotReturned
        [switch]$CaseInsensitive
    )
    $returned = $true
    if ($PSBoundParameters.ContainsKey('Object')) {
        $returned = Test-Prop $Object $Property
        $Current  = Get-Prop $Object $Property
    }
    $e = Normalize $Expected
    $c = Normalize $Current
    $status, $action =
        if ($null -eq $e)                              { 'SourceEmpty', 'None' }
        elseif (-not $returned)                        { 'NotReturned', 'None' }
        elseif ($CaseInsensitive -and $c -eq $e)       { 'Match', 'None' }
        elseif (-not $CaseInsensitive -and $c -ceq $e) { 'Match', 'None' }
        else                                           { 'Different', 'Update' }

    [ordered]@{
        field         = $Field
        source        = $Source        # d'où vient la valeur attendue
        expectedValue = $e
        currentValue  = $c
        status        = $status
        action        = $action
    }
}

function New-Target([string]$Name, $Obj, $ObjectId, [scriptblock]$BuildFields) {
    if ($null -eq $Obj) {
        return [ordered]@{ target = $Name; status = 'NotFound'; objectId = $null; fields = @() }
    }
    $fields = @(& $BuildFields)
    $diff = @($fields | Where-Object { $_.status -eq 'Different' }).Count
    [ordered]@{
        target   = $Name
        status   = if ($diff) { 'OutOfSync' } else { 'InSync' }
        objectId = $ObjectId
        fields   = $fields
    }
}

function Write-Result($obj) { $obj | ConvertTo-Json -Depth 10 -Compress }

# ---------- CHECK ----------
try {
    $script:Certificate = Get-ApiCertificate
    $id = [uri]::EscapeDataString($EmployeeId)

    # --- Opal ---
    $opalUser = $env:PSO_SECRET_PROD_RESTHEART_RO_USERNAME
    $opalPwd  = $env:PSO_SECRET_PROD_RESTHEART_RO_PASSWORD
    if (-not $opalUser -or -not $opalPwd) {
        throw 'Secret Opal absent : PSO_SECRET_PROD_RESTHEART_RO_USERNAME / _PASSWORD (Scripts:Secrets du Worker).'
    }
    $basic   = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${opalUser}:${opalPwd}"))
    $filter  = [uri]::EscapeDataString((@{ userid = $EmployeeId } | ConvertTo-Json -Compress))
    $opal    = Invoke-Api ($Api.Opal -f $filter) @{ Authorization = "Basic $basic" }

    if ($null -eq $opal -or $null -eq $opal.hr_info) {
        Write-Result ([ordered]@{
            employeeId = $EmployeeId; checkedAt = (Get-Date).ToUniversalTime().ToString('o')
            status = 'NotFound'; actionRequired = $false
            message = "Identite absente d'Opal"; targets = @()
        })
        exit 0
    }
    $hr = $opal.hr_info

    # --- Cibles ---
    $netinfra = Invoke-Api ($Api.AdNetinfra -f $id)
    $collab   = Invoke-Api ($Api.AdCollab   -f $id)
    $azure    = Invoke-Api ($Api.Azure      -f $id)

    $expectedDisplayName = New-DisplayName $hr
    $expectedStatut      = Get-OpalStatut $hr
    $netinfraMail        = Get-Prop $netinfra 'mail'

    # --- AD Netinfra (fra.net.intra) ---
    $tNetinfra = New-Target 'AdNetinfra' $netinfra (Get-Prop $netinfra 'objectGuid') {
        Compare-Field 'givenName'   'Opal.hr_info.firstname' $hr.firstname   -Object $netinfra -Property 'givenName'
        Compare-Field 'sn'          'Opal.hr_info.lastname'  $hr.lastname    -Object $netinfra -Property 'sn'
        Compare-Field 'initials'    "Opal.hr_info.$OpalDiscriminantProperty" (Get-Prop $hr $OpalDiscriminantProperty) -Object $netinfra -Property 'initials'
        Compare-Field 'displayName' 'Computed(lastname,firstname,discriminant)' $expectedDisplayName -Object $netinfra -Property 'displayName'
        Compare-Field 'department'  'Opal.hr_info.uo_name_N (dernier niveau)'   (Get-OpalOuName $hr) -Object $netinfra -Property 'department' -CaseInsensitive
        Compare-Field 'co'          'Opal.hr_info.country'   $hr.country     -Object $netinfra -Property 'co' -CaseInsensitive
    }

    # --- AD Collab (mercury.intra) ---
    # displayName : comparé à la valeur ATTENDUE (calculée depuis Opal), pas à la valeur actuelle
    # de Netinfra, sinon une erreur dans Netinfra serait recopiée dans Collab.
    # Primary SMTP : la source est le mail de Netinfra (géré là-bas, pas dans Opal).
    $collabSmtp = Get-PrimarySmtp $collab
    $tCollab = New-Target 'AdCollab' $collab (Get-Prop $collab 'objectGUID') {
        Compare-Field 'displayName'        'Computed(lastname,firstname,discriminant)' $expectedDisplayName -Object $collab -Property 'displayName'
        Compare-Field 'primarySmtpAddress' 'AdNetinfra.mail' $netinfraMail $collabSmtp -CaseInsensitive
        Compare-Field 'statut'             'Opal.hr_info.person_status_lbl' $expectedStatut (Get-StatutFromMail $collabSmtp) -CaseInsensitive
    }

    # --- Azure ---
    $tAzure = New-Target 'Azure' $azure (Get-Prop $azure 'id') {
        if ($AzureStatutProperty) {
            Compare-Field 'statut' 'Opal.hr_info.person_status_lbl' $expectedStatut -Object $azure -Property $AzureStatutProperty -CaseInsensitive
        } else {
            Compare-Field 'statut' 'Opal.hr_info.person_status_lbl' $expectedStatut (Get-StatutFromMail (Get-PrimarySmtp $azure)) -CaseInsensitive
        }
        Compare-Field 'opalLoop' 'Opal.hr_info.uo_full_code' $hr.uo_full_code -Object $azure -Property $AzureOpalLoopProperty
    }

    $targets = @($tNetinfra, $tCollab, $tAzure)
    $actionRequired = [bool](@($targets | Where-Object { $_.status -in 'OutOfSync', 'NotFound' }).Count)

    Write-Result ([ordered]@{
        employeeId     = $EmployeeId
        checkedAt      = (Get-Date).ToUniversalTime().ToString('o')
        status         = if ($actionRequired) { 'OutOfSync' } else { 'InSync' }
        actionRequired = $actionRequired
        targets        = $targets
    })
    exit 0
}
catch {
    Write-Result ([ordered]@{
        employeeId     = $EmployeeId
        checkedAt      = (Get-Date).ToUniversalTime().ToString('o')
        status         = 'Error'
        actionRequired = $false
        message        = $_.Exception.Message
        targets        = @()
    })
    exit 1
}