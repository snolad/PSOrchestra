param(
    [string]$Name = "monde",
    [int]$ExitCode = 0,
    [int]$Sleep = 0
)

if ($Sleep -gt 0) { Start-Sleep -Seconds $Sleep }

Write-Output "Bonjour $Name, ici PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
Write-Output "Exécuté par : $([Environment]::UserName)"

exit $ExitCode
