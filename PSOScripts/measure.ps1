# measure.ps1 - diagnostic du temps de lancement de PowerShell dans le contexte du Worker

Write-Output "Utilisateur      : $([Environment]::UserDomainName)\$([Environment]::UserName)"
Write-Output "Processus parent : $((Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId | ForEach-Object { (Get-Process -Id $_ -ErrorAction SilentlyContinue).ProcessName })"
Write-Output "LOCALAPPDATA     : $env:LOCALAPPDATA"
Write-Output "TEMP             : $env:TEMP"
Write-Output "Proxy WinHTTP    : $((netsh winhttp show proxy) -join ' ' -replace '\s+', ' ')"
Write-Output ""

$a = (Measure-Command { powershell -NoProfile -NonInteractive -Command exit }).TotalSeconds
Write-Output "Demarrage seul (5.1)           : $a s"

$b = (Measure-Command { powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$PSScriptRoot\hello.ps1" }).TotalSeconds
Write-Output "Demarrage + hello.ps1 (5.1)    : $b s"

$c = (Measure-Command { powershell -NoProfile -NonInteractive -Command "Get-Date | Out-Null" }).TotalSeconds
Write-Output "Demarrage + Get-Date (5.1)     : $c s"