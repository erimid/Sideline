; Inno Setup script for Sideline. Build from the repo root after compiling Sideline.exe:
;   iscc /DAppVersion=1.2.3 installer\Sideline.iss
; The installer lands in dist\.

#ifndef AppVersion
  #define AppVersion "0.0.0-dev"
#endif

#define AppName "Sideline"
#define AppExe  "Sideline.exe"

[Setup]
; Keep this AppId forever: it is how Windows recognises upgrades of the same app
AppId={{6F3B2A51-8C4E-4E7B-9C1D-5A2F0B7E9D43}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=Erimid
AppPublisherURL=https://github.com/erimid/sideline
AppSupportURL=https://github.com/erimid/sideline/issues
AppUpdatesURL=https://github.com/erimid/sideline/releases
; Per-user install: no admin prompt, lives in %LOCALAPPDATA%\Programs\Sideline
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
LicenseFile=..\LICENSE
SetupIconFile=..\assets\sideline.ico
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
OutputDir=..\dist
OutputBaseFilename=Sideline-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
MinVersion=10.0
; Sideline may be running during an upgrade or uninstall
CloseApplications=yes

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Shortcuts:"
Name: "startup"; Description: "Start Sideline &minimized when I sign in to Windows"; GroupDescription: "Startup:"; Flags: unchecked

[Files]
Source: "..\dist\{#AppExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\Sideline.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; "Start with Windows": a per-user Run entry, removed again on uninstall
Root: HKA; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#AppName}"; \
  ValueData: """{app}\{#AppExe}"" -Minimized"; Tasks: startup; Flags: uninsdeletevalue

[Run]
Filename: "{app}\{#AppExe}"; Description: "Launch {#AppName}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Temporary restore shortcuts Sideline may have left behind
Type: filesandordirs; Name: "{localappdata}\Temp\Sideline"

[Code]
// Settings and any apps still waiting to be restored live in %APPDATA%\Sideline.
// Ask before deleting them, so a reinstall keeps your choices.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    DataDir := ExpandConstant('{userappdata}\Sideline');
    if DirExists(DataDir) and not UninstallSilent then
      if MsgBox('Also delete your Sideline settings?' + #13#10#13#10 +
                'If Sideline still has apps waiting to be restored, they will be forgotten.',
                mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
        DelTree(DataDir, True, True, True);
  end;
end;
