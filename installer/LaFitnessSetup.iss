; Script generated for Inno Setup 6
; Lá Fitness Gym Management System Installer
;
; IMPORTANT - DATA SAFETY:
; All gym data (database, WhatsApp session, member QR codes, check-in photos) is stored in
;   %APPDATA%\LaFitnessGym   (C:\Users\<name>\AppData\Roaming\LaFitnessGym)
; and is NEVER installed or deleted by this setup / uninstaller. Uninstalling or reinstalling
; the app keeps all members & attendance. Older versions that stored data inside the install
; folder are migrated automatically on first launch.

#define MyAppName "Lá Fitness Gym"
#define MyAppVersion "2.3.0"
#define MyAppPublisher "Lá Fitness"
#define MyAppExeName "LaFitnessGym.exe"

[Setup]
AppId={{8B3F2A41-79A1-4D3C-B61E-C9A8E2B45001}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\La Fitness Gym
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
OutputDir=d:\GYMSYSTEM\installer
OutputBaseFilename=LaFitnessSetup
SetupIconFile=d:\GYMSYSTEM\installer\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
; Always install with admin privileges so Windows Firewall rules and VC++ runtime can be registered cleanly
PrivilegesRequired=admin
DisableDirPage=no
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
; Application + backend code only. User data (database, WhatsApp session, QR codes) is excluded on purpose.
Source: "d:\GYMSYSTEM\installer\staging\*"; DestDir: "{app}"; Excludes: "gym_backend.db*,whatsapp_auth_session,backend\public\qrcodes,server_error.log"; Flags: ignoreversion recursesubdirs createallsubdirs
; Default clean database with pre-configured fee structure (Standard, Electric, Add-ons, Registration 2000).
; Installed directly to %APPDATA%\LaFitnessGym ONLY if one doesn't exist, and NEVER deleted on uninstall!
Source: "d:\GYMSYSTEM\installer\staging\backend\gym_backend.db"; DestDir: "{userappdata}\LaFitnessGym"; DestName: "gym_backend.db"; Flags: onlyifdoesntexist uninsneveruninstall
; Microsoft Visual C++ runtime DLLs (MSVCP140.dll, VCRUNTIME140.dll, ...) placed next to the app and the
; bundled Node runtime so the app starts even on PCs without the Visual C++ Redistributable installed.
Source: "d:\GYMSYSTEM\installer\vcredist\*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "d:\GYMSYSTEM\installer\vcredist\*.dll"; DestDir: "{app}\runtime"; Flags: ignoreversion
; Official Visual C++ Redistributable installer (only run if it is not already installed on the PC)
Source: "d:\GYMSYSTEM\installer\vcredist\vc_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall; Check: VCRedistNeeded

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\{#MyAppExeName}"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{tmp}\vc_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Installing Microsoft Visual C++ Runtime..."; Flags: waituntilterminated shellexec; Check: VCRedistNeeded
Filename: "netsh"; Parameters: "advfirewall firewall add rule name=""La Fitness Gym Server"" dir=in action=allow program=""{app}\runtime\node.exe"" enable=yes profile=any"; Flags: runhidden
Filename: "netsh"; Parameters: "advfirewall firewall add rule name=""La Fitness Gym Port 5000"" dir=in action=allow protocol=TCP localport=5000 enable=yes profile=any"; Flags: runhidden
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "netsh"; Parameters: "advfirewall firewall delete rule name=""La Fitness Gym Server"""; Flags: runhidden; RunOnceId: "RemoveFirewallRuleServer"
Filename: "netsh"; Parameters: "advfirewall firewall delete rule name=""La Fitness Gym Port 5000"""; Flags: runhidden; RunOnceId: "RemoveFirewallRulePort"

[Code]
function VCRedistNeeded: Boolean;
var
  Installed: Cardinal;
begin
  Result := True;
  if RegQueryDWordValue(HKLM64, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64', 'Installed', Installed) then
  begin
    if Installed = 1 then
      Result := False;
  end;
end;
