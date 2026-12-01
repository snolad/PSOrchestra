<#
.SYNOPSIS
  CHECK d'une identité : compare Opal (référentiel RH) avec AD Netinfra, AD Collab et Azure.
  Ne modifie rien. Écrit un seul objet JSON sur la sortie standard.

  Règles (tableau) :
    AD Netinfra : givenName, sn, initials (Opal Discriminant), displayName (composé),
                  department (Opal OU name), co (Opal Country name)
    AD Collab   : displayName (= displayName attendu dans AD Netinfra)
                  primary SMTP (= mail de AD Netinfra), statut INTERNAL/EXTERNAL
    Azure       : statut INTERNAL/EXTERNAL, Opal loop (…/…/…/…)

  Les "À ADAPTER" : URLs des API, noms des propriétés renvoyées par tes API, format du displayName.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$EmployeeId)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

# ---------- À ADAPTER : tes API ----------
$Api = @{
    Opal       = 'https://api-opal.corp.local/identities/{0}'
    AdNetinfra = 'https://api-ad.corp.local/netinfra/users/{0}'
    AdCollab   = 'https://api-ad.corp.local/collab/users/{0}'
    Azure      = 'https://api-azure.corp.local/users/{0}'
}

# ---------- À ADAPTER : format du displayName ----------
function New-DisplayName($opal) {
    # Exemple : "DUPONT Jean (JD)" → à remplacer par la règle officielle
    $parts = @($opal.LastName.ToUpper(), $opal.FirstName)
    $dn = ($parts | Where-Object { $_ }) -join ' '
    if ($opal.Discriminant) { $dn += " ($($opal.Discriminant))" }
    $dn
}

# ---------- Utilitaires ----------
function Get-FromApi([string]$template) {
    $uri = $template -f [uri]::EscapeDataString($EmployeeId)
    try { Invoke-RestMethod -Uri $uri -Method Get -UseDefaultCredentials }
    catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { return $null }
        throw
    }
}

function Normalize([string]$s) {
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    (($s.Trim() -split '\s+') -join ' ').Normalize([Text.NormalizationForm]::FormC)
}

function Get-PrimarySmtp($user) {
    # proxyAddresses : l'adresse principale est celle préfixée "SMTP:" en majuscules
    $primary = @($user.proxyAddresses) | Where-Object { $_ -cmatch '^SMTP:' } | Select-Object -First 1
    if ($primary) { return $primary.Substring(5) }
    $user.primarySmtpAddress
}

function Compare-Field {
    param(
        [string]$Field, [string]$Source,
        $Expected, $Current,
        [switch]$CaseInsensitive
    )
    $e = Normalize $Expected
    $c = Normalize $Current
    $status, $action =
        if ($null -eq $e)                                  { 'SourceEmpty', 'None' }
        elseif ($CaseInsensitive -and $c -eq $e)           { 'Match', 'None' }
        elseif (-not $CaseInsensitive -and $c -ceq $e)     { 'Match', 'None' }
        else                                               { 'Different', 'Update' }

    [ordered]@{
        field         = $Field
        source        = $Source        # d'où vient la valeur attendue
        expectedValue = $e
        currentValue  = $c
        status        = $status
        action        = $action
    }
}

function New-Target([string]$Name, $Obj, [scriptblock]$BuildFields) {
    if ($null -eq $Obj) {
        return [ordered]@{ target = $Name; status = 'NotFound'; objectId = $null; fields = @() }
    }
    $fields = @(& $BuildFields)
    $diff = @($fields | Where-Object { $_.status -eq 'Different' }).Count
    [ordered]@{
        target   = $Name
        status   = if ($diff) { 'OutOfSync' } else { 'InSync' }
        objectId = $Obj.id
        fields   = $fields
    }
}

# ---------- CHECK ----------
try {
    $opal = Get-FromApi $Api.Opal
    if ($null -eq $opal) {
        [ordered]@{ employeeId = $EmployeeId; status = 'NotFound'; actionRequired = $false
                    message = 'Identité absente de Opal'; targets = @() } | ConvertTo-Json -Depth 10 -Compress
        exit 0
    }

    $netinfra = Get-FromApi $Api.AdNetinfra
    $collab   = Get-FromApi $Api.AdCollab
    $azure    = Get-FromApi $Api.Azure

    $expectedDisplayName = New-DisplayName $opal

    # --- AD Netinfra ---  (À ADAPTER : noms de propriétés Opal / API AD)
    $tNetinfra = New-Target 'AdNetinfra' $netinfra {
        Compare-Field 'givenName'   'Opal.FirstName'    $opal.FirstName      $netinfra.givenName
        Compare-Field 'sn'          'Opal.LastName'     $opal.LastName       $netinfra.sn
        Compare-Field 'initials'    'Opal.Discriminant' $opal.Discriminant   $netinfra.initials
        Compare-Field 'displayName' 'Computed(FirstName,LastName,Discriminant)' $expectedDisplayName $netinfra.displayName
        Compare-Field 'department'  'Opal.OuName'       $opal.OuName         $netinfra.department
        Compare-Field 'co'          'Opal.CountryName'  $opal.CountryName    $netinfra.co -CaseInsensitive
    }

    # --- AD Collab ---
    # displayName : on compare à la valeur ATTENDUE (calculée depuis Opal), pas à la valeur
    # actuelle de Netinfra, sinon une erreur dans Netinfra serait recopiée dans Collab.
    # Primary SMTP : la source est le mail de Netinfra (géré là-bas, pas dans Opal).
    $tCollab = New-Target 'AdCollab' $collab {
        Compare-Field 'displayName' 'Computed(FirstName,LastName,Discriminant)' $expectedDisplayName $collab.displayName
        Compare-Field 'primarySmtpAddress' 'AdNetinfra.mail' $netinfra.mail (Get-PrimarySmtp $collab) -CaseInsensitive
        Compare-Field 'statut'      'Opal.Statut'       $opal.Statut         $collab.statut -CaseInsensitive
    }

    # --- Azure ---
    $tAzure = New-Target 'Azure' $azure {
        Compare-Field 'statut'   'Opal.Statut' $opal.Statut $azure.statut -CaseInsensitive
        Compare-Field 'opalLoop' 'Opal.Loop'   $opal.Loop   $azure.opalLoop
    }

    $targets = @($tNetinfra, $tCollab, $tAzure)
    $actionRequired = [bool](@($targets | Where-Object { $_.status -in 'OutOfSync', 'NotFound' }).Count)

    [ordered]@{
        employeeId     = $EmployeeId
        checkedAt      = (Get-Date).ToUniversalTime().ToString('o')
        status         = if ($actionRequired) { 'OutOfSync' } else { 'InSync' }
        actionRequired = $actionRequired
        targets        = $targets
    } | ConvertTo-Json -Depth 10 -Compress
    exit 0
}
catch {
    [ordered]@{
        employeeId     = $EmployeeId
        checkedAt      = (Get-Date).ToUniversalTime().ToString('o')
        status         = 'Error'
        actionRequired = $false
        message        = $_.Exception.Message
        targets        = @()
    } | ConvertTo-Json -Depth 10 -Compress
    exit 1
}
