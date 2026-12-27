; ============================================================================
; InkPaper Windows installer - Inno Setup 6 script
;
; Build (run from project root):
;   ISCC.exe /DMyAppVersion=1.1.159 /DMyOutputDir=build\windows\installer `
;       scripts\windows\inkpaper_setup.iss
;
; Both macros below can be overridden from the ISCC command line with /D... ;
; the defaults only apply when the macro is not predefined.
;
; Encoding: this file intentionally stays pure ASCII (English entries and
; comments). No Chinese strings, so no UTF-8 BOM / code page is required.
; If localized wizard text is added later, save as UTF-8 with BOM and add the
; matching language entries under [Languages].
;
; NOTE: the Pascal [Code] block has not been compiled by a real ISCC run in
; this WP; it should be re-validated on a machine with Inno Setup 6 installed.
; ============================================================================

#ifndef MyAppVersion
#define MyAppVersion "1.1.159"
#endif

#ifndef MyOutputDir
#define MyOutputDir "..\..\build\windows\installer"
#endif

[Setup]
AppName=InkPaper
AppVersion={#MyAppVersion}
AppPublisher=InkPaper
; Stable GUID: never change after first release, otherwise upgrades and the
; registered uninstaller will be treated as a different product.
AppId={{8F3C2A41-7B9D-4E62-9C1A-2D5E6F7A8B90}
AppMutex=Local\InkPaper_SingleInstance_Mutex
; Default to the standard install root matching PrivilegesRequired (per-user
; LocalAppData\Programs\InkPaper or machine-wide Program Files\InkPaper).
DefaultDirName={autopf}\InkPaper
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#MyOutputDir}
OutputBaseFilename=InkPaper-Setup-{#MyAppVersion}
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\inkpaper.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes
MinVersion=10.0.14393
CloseApplications=yes
RestartApplications=no
SetupLogging=yes
DisableWelcomePage=no
Uninstallable=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "urlscheme"; Description: "Register inkpaper:// URL scheme"; GroupDescription: "Other options:"

[Files]
; Release output produced by `flutter build windows --release`.
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{autoprograms}\InkPaper"; Filename: "{app}\inkpaper.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\InkPaper"; Filename: "{app}\inkpaper.exe"; WorkingDir: "{app}"; Tasks: "desktopicon"

[Registry]
; Optional inkpaper:// protocol registration. Using HKA writes under HKCU for
; per-user installs and HKLM for all-users installs; uninsdeletekey removes the
; keys when InkPaper is uninstalled.
Root: HKA; Subkey: "Software\Classes\inkpaper"; ValueType: string; ValueName: ""; ValueData: "URL:InkPaper"; Flags: uninsdeletekey; Tasks: "urlscheme"
Root: HKA; Subkey: "Software\Classes\inkpaper"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""; Flags: uninsdeletekey; Tasks: "urlscheme"
Root: HKA; Subkey: "Software\Classes\inkpaper\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\inkpaper.exe"""; Flags: uninsdeletekey; Tasks: "urlscheme"
Root: HKA; Subkey: "Software\Classes\inkpaper\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\inkpaper.exe"" ""%1"""; Flags: uninsdeletekey; Tasks: "urlscheme"
; Remove autostart Run entry on uninstall without creating it during install.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "InkPaper"; Flags: uninsdeletevalue dontcreatekey

[Run]
; Optional first launch after install; skipped silently during unattended install.
Filename: "{app}\inkpaper.exe"; Description: "Launch InkPaper now"; Flags: nowait skipifsilent postinstall

[Code]
// ----------------------------------------------------------------------------
// Uninstall data retention policy.
//
// User data lives under %APPDATA%\com.didichou\InkPaper (Windows per-user
// application support directory; the on-disk folder name uses lowercase
// `inkpaper`, which is the same case-insensitive directory on Windows).
//
// Default: KEEP the user data. The uninstaller only removes {app} (the
// install directory). The user must explicitly choose to delete the data, so
// a careless click cannot wipe notes and attachments.
// ----------------------------------------------------------------------------
var
  DeleteUserData: Boolean;

function InitializeUninstall(): Boolean;
var
  AppDataDir: String;
  MsgResult: Integer;
begin
  DeleteUserData := False;
  Result := True;
  AppDataDir := ExpandConstant('{userappdata}\com.didichou\InkPaper');
  if (not UninstallSilent()) and DirExists(AppDataDir) then
  begin
    // MB_DEFBUTTON1: the default button is "Yes" = keep the data.
    MsgResult := MsgBox(
      'Do you want to keep your InkPaper notes and settings in' #13#10 +
      AppDataDir + '?' #13#10 #13#10 +
      'Choose No only if you want to permanently delete all user data.',
      mbConfirmation, MB_YESNO or MB_DEFBUTTON1);
    DeleteUserData := (MsgResult = mrNo);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  AppDataDir: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    if DeleteUserData then
    begin
      AppDataDir := ExpandConstant('{userappdata}\com.didichou\InkPaper');
      if DirExists(AppDataDir) then
      begin
        DelTree(AppDataDir, True, True, True);
      end;
    end;
  end;
end;
