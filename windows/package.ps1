# Builds windows\output\Ghostpane-Setup.exe. Needs the .NET SDK, Visual Studio's C++ tools and Inno Setup.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

$mpvVersion = 'v0.42.0'
$mpvHash = '8dd69cbab079086765fa5d873c09513b2834b85d146c1301718a757e8c0595ef'

dotnet publish App\Ghostpane.csproj -c Release -o dist
if ($LASTEXITCODE) { throw 'build failed' }

New-Item -ItemType Directory -Force dist\mpv, download | Out-Null
$zip = 'download\mpv.zip'
$mpvSite = 'https://github.com/mpv-player/mpv'
Invoke-WebRequest "$mpvSite/releases/download/$mpvVersion/mpv-$mpvVersion-x86_64-pc-windows-msvc.zip" -OutFile $zip
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $mpvHash) { throw 'mpv: wrong checksum' }
Expand-Archive $zip download\mpv -Force
Copy-Item download\mpv\mpv.exe, download\mpv\vulkan-1.dll dist\mpv

# mpv needs the Visual C++ runtime, which many PCs do not have.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -property installationPath
$crt = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object FullName | Select-Object -Last 1
if (-not $crt) { throw 'Visual C++ runtime not found' }
foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') { Copy-Item "$($crt.FullName)\$dll" dist\mpv }

# mpv is a separate program under the GPL.
foreach ($file in 'LICENSE.GPL', 'Copyright') {
    Invoke-WebRequest "https://raw.githubusercontent.com/mpv-player/mpv/$mpvVersion/$file" -OutFile "dist\mpv\$file.txt"
}
Set-Content dist\mpv\SOURCE.txt "mpv $mpvVersion, unmodified, from $mpvSite/releases/tag/$mpvVersion`r`nSource code: $mpvSite/tree/$mpvVersion"
Copy-Item ..\LICENSE dist\LICENSE.txt

$iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
if (-not (Test-Path $iscc)) { $iscc = (Get-Command iscc.exe).Source }
& $iscc /Qp installer.iss
if ($LASTEXITCODE) { throw 'installer failed' }
