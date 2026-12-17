#define MyAppName "La Fitness Kiosk (Windows Tablet)"
#define MyAppVersion "1.0.1"
#define MyAppPublisher "La Fitness"
#define MyAppExeName "tablet_app.exe"

[Setup]
AppId={{B9D4A1F2-883E-4C91-9A2B-7E6F5D4C3B2A}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\La Fitness Kiosk
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=d:\GYMSYSTEM\installer
OutputBaseFilename=LaFitnessWindowsTabletSetup
SetupIconFile=d:\GYMSYSTEM\installer\app_icon.ico
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "d:\GYMSYSTEM\windows_tablet_app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "d:\GYMSYSTEM\installer\app_icon.ico"; DestDir: "{app}"; Flags: ignoreversion
; Microsoft Visual C++ runtime DLLs (MSVCP140.dll, VCRUNTIME140.dll, ...) so the kiosk starts on any Windows tablet
Source: "d:\GYMSYSTEM\installer\vcredist\*.dll"; DestDir: "{app}"; Flags: ignoreversion
; Official Visual C++ Redistributable installer (only run if it is not already installed)
Source: "d:\GYMSYSTEM\installer\vcredist\vc_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall; Check: VCRedistNeeded

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\app_icon.ico"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\app_icon.ico"; Tasks: desktopicon

[Run]
Filename: "{tmp}\vc_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Installing Microsoft Visual C++ Runtime..."; Flags: waituntilterminated shellexec; Check: VCRedistNeeded
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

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
