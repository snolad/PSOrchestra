param([string]$Nom)

$ErrorActionPreference = 'Stop'
$WarningPreference     = 'SilentlyContinue'   # sinon les avertissements se mélangent au JSON
$ProgressPreference    = 'SilentlyContinue'

$resultat = [pscustomobject]@{
    nom    = $Nom
    date   = (Get-Date).ToString('o')
    disques = @(Get-PSDrive -PSProvider FileSystem | Select-Object Name, Used, Free)
}

$resultat | ConvertTo-Json -Depth 10 -Compress