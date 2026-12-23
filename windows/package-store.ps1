# Builds windows\output\Ghostpane-Store.msix from windows\dist. Run package.ps1 first.
# The package is not signed: the Microsoft Store signs it. store\identity.json must
# hold the values shown in Partner Center, under Product identity.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$identity = Get-Content store\identity.json -Raw | ConvertFrom-Json
$version = [version]([xml](Get-Content App\Ghostpane.csproj)).Project.PropertyGroup.Version
# The Store refuses versions starting with 0, and they can only go up: 0.3.1
# becomes 1.0.301. The first version after 0.x must therefore be at least 1.1.0.
if ($version.Major -eq 0) { $version = [version]"1.0.$($version.Minor * 100 + $version.Build)" }
New-Item -ItemType Directory -Force dist-store, output | Out-Null
Copy-Item dist\* dist-store -Recurse -Force
Copy-Item store\Assets dist-store -Recurse -Force
$manifest = Get-Content store\AppxManifest.xml -Raw
$manifest = $manifest.Replace('@version@', $version.ToString(3))
foreach ($key in 'name', 'publisher', 'publisherDisplayName') {
    $manifest = $manifest.Replace("@$key@", [System.Security.SecurityElement]::Escape($identity.$key))
}
Set-Content dist-store\AppxManifest.xml $manifest -Encoding utf8

$makeappx = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\makeappx.exe" | Sort-Object FullName | Select-Object -Last 1
$log = & $makeappx.FullName pack /o /d dist-store /p output\Ghostpane-Store.msix 2>&1
if ($LASTEXITCODE) { throw "makeappx: $($log | Select-String error)" }
