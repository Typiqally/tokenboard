; The installer, built by Scripts/package-windows.ps1. It installs for one user without asking for an administrator,
; and keeps the user's history when Tokenboard is removed.
[Setup]
AppId={{9B1E6C52-7A0D-4B7E-8F43-2D5C61E0A97B}
AppName=Tokenboard
AppVersion={#Version}
AppVerName=Tokenboard {#Version}
AppPublisher=Tokenboard contributors
AppPublisherURL=https://github.com/Typiqally/tokenboard
VersionInfoVersion={#Version}
SourceDir={#Files}
OutputDir={#Output}
OutputBaseFilename=Tokenboard-{#Version}-windows-x64-setup
SetupIconFile=tokenboard.ico
UninstallDisplayIcon={app}\tokenboard-app.exe
UninstallDisplayName=Tokenboard
PrivilegesRequired=lowest
DefaultDirName={autopf}\Tokenboard
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
WizardStyle=modern
MinVersion=10.0.17763
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
Compression=lzma2/max
SolidCompression=yes
; The app is asked to end itself, below; the way Windows does it would not find an app without a window.
CloseApplications=no

[Files]
Source: "tokenboard-app.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "tokenboard-pricing.json"; DestDir: "{app}"; Flags: ignoreversion
Source: "tokenboard.png"; DestDir: "{app}"; Flags: ignoreversion
Source: "fonts\*"; DestDir: "{app}\fonts"; Flags: ignoreversion
Source: "about.json"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Tokenboard"; Filename: "{app}\tokenboard-app.exe"; AppUserModelID: "com.tokenboard.Tokenboard"

[Registry]
; The app adds these itself: starting with Windows, and what Windows needs to show its notifications.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "Tokenboard"; Flags: dontcreatekey uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"; ValueType: none; ValueName: "Tokenboard"; Flags: dontcreatekey uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\com.tokenboard.Tokenboard"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{6D0A5C1E-2B57-4F0C-9E31-5A7C42D890B6}"; Flags: dontcreatekey uninsdeletekey

[Run]
Filename: "{app}\tokenboard-app.exe"; Description: "Open Tokenboard"; Flags: nowait postinstall skipifsilent

[Code]
{ Lets a running copy finish what it writes. True when none is left. }
function EndRunningCopy(): Boolean;
var
  Status: Integer;
  App: String;
begin
  App := ExpandConstant('{app}\tokenboard-app.exe');
  Result := not FileExists(App) or (Exec(App, '--quit', '', SW_HIDE, ewWaitUntilTerminated, Status) and (Status = 0));
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not EndRunningCopy() then
    Result := 'Tokenboard is still busy. Quit it from its icon next to the clock, then try again.';
end;

function InitializeUninstall(): Boolean;
begin
  Result := EndRunningCopy();
  if not Result then
    SuppressibleMsgBox('Tokenboard is still busy. Quit it from its icon next to the clock, then try again.', mbError, MB_OK, IDOK);
end;
