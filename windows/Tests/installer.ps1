# Installs Ghostpane-Setup.exe on this machine, checks the result, and uninstalls. For the automated builds.
$ErrorActionPreference = 'Stop'
$app = "$env:ProgramFiles\Ghostpane"
$failures = 0
function Check($name, $ok, $detail) {
    if ($ok) { Write-Host "ok   $name $detail" }
    else { $script:failures++; Write-Host "::error::$name $detail" }
}
function Setup($exe) {
    $p = Start-Process $exe '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -PassThru
    if (-not $p.WaitForExit(120000)) { throw "$exe did not finish" }
    return $p.ExitCode
}

$setup = "$PSScriptRoot\..\output\Ghostpane-Setup.exe"
Check 'install' ((Setup $setup) -eq 0)

$log = "$env:RUNNER_TEMP\self-test.log"
$p = Start-Process "$app\Ghostpane.exe" "--self-test `"$log`"" -PassThru
if (-not $p.WaitForExit(60000)) { $p.Kill(); Check 'self-test' $false 'did not finish' }
Get-Content $log | ForEach-Object { Check 'self-test' ($_ -like 'ok*') $_ }

$rule = netsh advfirewall firewall show rule name=Ghostpane verbose | Out-String
Check 'firewall rule' ($rule -match 'LocalSubnet' -and $rule -match 'Ghostpane\.exe')

$ghostpane = Start-Process "$app\Ghostpane.exe" '--background' -PassThru
$client = $null
for ($i = 0; $i -lt 40 -and -not $client; $i++) {
    Start-Sleep -Milliseconds 250
    try { $client = New-Object System.Net.Sockets.TcpClient '127.0.0.1', 47800 } catch { }
}
Check 'listens' ($null -ne $client)
if ($client) { $client.Close() }
$run = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run').Ghostpane
Check 'starts at login' ($run -eq "`"$app\Ghostpane.exe`" --background") $run

function Memory { $ghostpane.Refresh(); [math]::Round($ghostpane.PrivateMemorySize64 / 1MB) }
Start-Sleep 3
$ghostpane.Refresh()
Check 'no window in the background' ($ghostpane.MainWindowHandle -eq 0)
$idle = Memory
$again = Start-Process "$app\Ghostpane.exe" -PassThru
Check 'single instance' ($again.WaitForExit(10000) -and -not $ghostpane.HasExited)
Start-Sleep 3
$ghostpane.Refresh()
Check 'opening it again shows the window' ($ghostpane.MainWindowHandle -ne 0)
$open = Memory
$ghostpane.CloseMainWindow() | Out-Null
Start-Sleep 2
Check 'keeps running once the window is closed' (-not $ghostpane.HasExited)
Check 'memory' ($idle -lt 60 -and $open -lt 80) "$idle MB in the background, $open MB with the window"
Write-Host "::notice::Private memory: $idle MB in the background, $open MB with the window"

Check 'update while running' ((Setup $setup) -eq 0)
Check 'uninstall' ((Setup "$app\unins000.exe") -eq 0)
Start-Sleep 3
Check 'files removed' (-not (Test-Path "$app\Ghostpane.exe"))
exit $failures
