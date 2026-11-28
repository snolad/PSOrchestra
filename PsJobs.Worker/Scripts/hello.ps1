param(
    [string]$Name = "monde",
    [int]$ExitCode = 0
)

Write-Output "Bonjour $Name, ici PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
Write-Output "Exécuté par : $([Environment]::UserName)"

exit $ExitCode
