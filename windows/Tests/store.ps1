# Installs the Store version from windows\dist-store on this machine and checks it. For the automated builds.
$ErrorActionPreference = 'Stop'
$failures = 0
function Check($name, $ok, $detail) {
    if ($ok) { Write-Host "ok   $name $detail" }
    else { $script:failures++; Write-Host "::error::store: $name $detail" }
}
# Developer mode allows a package that is not signed yet.
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock /t REG_DWORD /f /v AllowDevelopmentWithoutDevLicense /d 1 | Out-Null
try { Add-AppxPackage -Register "$PSScriptRoot\..\dist-store\AppxManifest.xml" }
catch { Write-Host "::error::store: install $_"; exit 1 }

$name = (Get-Content "$PSScriptRoot\..\store\identity.json" -Raw | ConvertFrom-Json).name
$package = Get-AppxPackage $name
Check 'installed' ($null -ne $package) $package.PackageFullName
Check 'identity given by the Store' ($package.PackageFamilyName -eq 'JustThinkingHard.Ghostpane_e6whq6traw0sr') $package.PackageFamilyName
Check 'version accepted by the Store' ($package.Version -match '^[1-9]\d*\.\d+\.\d+\.0$') $package.Version
Start-Process explorer.exe "shell:AppsFolder\$($package.PackageFamilyName)!Ghostpane"
$client = $null
for ($i = 0; $i -lt 60 -and -not $client; $i++) {
    Start-Sleep -Milliseconds 500
    try { $client = New-Object System.Net.Sockets.TcpClient '127.0.0.1', 47800 } catch { }
}
Check 'listens' ($null -ne $client)
if ($client) { $client.Close() }
$process = Get-Process Ghostpane -ErrorAction SilentlyContinue | Select-Object -First 1
# It starts listening shortly before it shows its window.
for ($i = 0; $i -lt 40 -and $process -and $process.MainWindowHandle -eq 0; $i++) {
    Start-Sleep -Milliseconds 250
    $process.Refresh()
}
Check 'shows its window' ($process -and $process.MainWindowHandle -ne 0) "after $($i * 250) ms"
$run = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -ErrorAction SilentlyContinue).Ghostpane
Check 'leaves startup to Windows' (-not $run) $run
if ($process) { Stop-Process $process }
Start-Sleep 1
Remove-AppxPackage $package.PackageFullName
Check 'removed' (-not (Get-AppxPackage $name))
exit $failures
