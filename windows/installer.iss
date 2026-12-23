; Builds Ghostpane-Setup.exe with Inno Setup. Expects the app, with mpv, in windows\dist.
[Setup]
AppId={{6B0B4C52-6E9B-4B5E-9B0E-3C6A2F2D7A11}
AppName=Ghostpane
AppVersion=0.3.1
AppPublisher=JustThinkingHard
AppPublisherURL=https://github.com/JustThinkingHard/ghostpane
DefaultDirName={autopf}\Ghostpane
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.18362
OutputDir=output
OutputBaseFilename=Ghostpane-Setup
SetupIconFile=App\Ghostpane.ico
UninstallDisplayIcon={app}\Ghostpane.exe
WizardStyle=modern
Compression=lzma2
SolidCompression=yes

[Files]
Source: "dist\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\Ghostpane"; Filename: "{app}\Ghostpane.exe"

[Registry]
; The app manages its own entry, per user. 0.2.0 had one for every user.
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "Ghostpane"; Flags: deletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "Ghostpane"; Flags: uninsdeletevalue dontcreatekey
Root: HKCU; Subkey: "Software\Ghostpane"; ValueType: none; Flags: uninsdeletekey dontcreatekey

[Run]
; Every profile, since Windows often marks home networks as public, but only from the local network.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=Ghostpane"; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=Ghostpane dir=in action=allow protocol=TCP program=""{app}\Ghostpane.exe"" remoteip=localsubnet profile=any"; Flags: runhidden
Filename: "{app}\Ghostpane.exe"; Description: "Start Ghostpane"; Flags: nowait postinstall runasoriginaluser skipifsilent

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/f /im Ghostpane.exe"; Flags: runhidden; RunOnceId: "stop"
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=Ghostpane"; Flags: runhidden; RunOnceId: "firewall"

[Code]
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  { An update cannot replace the program while it runs. }
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/f /im Ghostpane.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Sleep(500);
  Result := '';
end;
