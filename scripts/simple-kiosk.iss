#ifndef SourceDir
  #error SourceDir must be provided with /DSourceDir=<path>
#endif
#ifndef AppVersion
  #error AppVersion must be provided with /DAppVersion=<version>
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

#define AppName "여의도성당Signage"
#define AppExeName "ysignage.exe"
#define LauncherExeName "ysignage_launcher.exe"

[Setup]
AppId={{6C95C054-1458-4B4C-9458-1420CA590CA6}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisherURL=https://github.com/cuniverse/simple-kiosk
AppSupportURL=https://github.com/cuniverse/simple-kiosk/issues
AppUpdatesURL=https://github.com/cuniverse/simple-kiosk/releases
DefaultDirName={code:GetInstallDir}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
OutputDir={#OutputDir}
OutputBaseFilename=simple-kiosk-windows-setup-{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
RestartApplications=no
UsePreviousAppDir=no
UninstallDisplayIcon={app}\versions\{#AppVersion}\{#AppExeName}
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#AppName}
VersionInfoDescription={#AppName}

[Dirs]
Name: "{app}\config"
Name: "{app}\media"
Name: "{app}\exdata"
Name: "{app}\themes"
Name: "{app}\fonts"
Name: "{app}\state"
Name: "{app}\stats"
Name: "{app}\logs"
Name: "{app}\downloads"
Name: "{app}\updater"
Name: "{app}\versions"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}\versions\{#AppVersion}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#SourceDir}\prerequisites\vc_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall; AfterInstall: InstallVisualCppRuntime
Source: "{#SourceDir}\prerequisites\MicrosoftEdgeWebview2Setup.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall; Check: NeedsWebView2; AfterInstall: InstallWebView2
Source: "{#SourceDir}\{#LauncherExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\USER_MANUAL.html"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\updater\*"; DestDir: "{app}\updater"; Flags: ignoreversion recursesubdirs createallsubdirs

[InstallDelete]
Type: files; Name: "{app}\launcher.ps1"
Type: files; Name: "{app}\SimpleKiosk.cmd"
Type: files; Name: "{userstartup}\Simple Kiosk.lnk"
Type: files; Name: "{userstartup}\SimpleKiosk.lnk"
Type: files; Name: "{userstartup}\여의도성당Signage.lnk"
Type: files; Name: "{userdesktop}\Simple Kiosk.lnk"
Type: files; Name: "{userdesktop}\SimpleKiosk.lnk"
Type: filesandordirs; Name: "{userprograms}\Simple Kiosk"
Type: files; Name: "{app}\USER_MANUAL.md"

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#LauncherExeName}"; WorkingDir: "{app}"
Name: "{group}\{#AppName} 사용자 매뉴얼"; Filename: "{app}\USER_MANUAL.html"
Name: "{group}\{#AppName} 제거"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#LauncherExeName}"; WorkingDir: "{app}"; Tasks: desktopicon
Name: "{userstartup}\{#AppName}"; Filename: "{app}\{#LauncherExeName}"; Parameters: "--startup-mode signage"; WorkingDir: "{app}"; Tasks: startup

[Tasks]
Name: "startup"; Description: "Windows 로그인 직후 {#AppName} 자동 실행"; GroupDescription: "자동 실행:"
Name: "desktopicon"; Description: "바탕 화면 바로가기 만들기"; GroupDescription: "추가 바로가기:"; Flags: unchecked
Name: "firewall"; Description: "사설 네트워크에서 WEB 관리 자동 허용 (권장, 관리자 승인 1회)"; GroupDescription: "네트워크:"

[Run]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\updater\configure-installer.ps1"" -InstallRoot ""{app}"" -Version ""{#AppVersion}"""; Flags: runhidden waituntilterminated
Filename: "{app}\{#LauncherExeName}"; WorkingDir: "{app}"; Description: "{#AppName} 실행"; Flags: nowait postinstall skipifsilent

[Code]
var
  DeleteUserData: Boolean;

function ConfigureFirewall(const Action: String): Boolean;
var
  ResultCode: Integer;
  PowerShell: String;
  ScriptPath: String;
  Parameters: String;
begin
  ResultCode := -1;
  PowerShell := ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe');
  ScriptPath := ExpandConstant('{app}\updater\configure-firewall.ps1');
  Parameters :=
    '-NoProfile -ExecutionPolicy Bypass -File "' + ScriptPath + '"' +
    ' -Action ' + Action + ' -InstallRoot "' + ExpandConstant('{app}') + '"';
  Result :=
    ShellExec(
      'runas', PowerShell, Parameters, '', SW_HIDE,
      ewWaitUntilTerminated, ResultCode) and
    (ResultCode = 0);
end;

function ConfigureStartup(const Action: String): Boolean;
var
  ResultCode: Integer;
begin
  ResultCode := -1;
  Result := Exec(
    ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
    ExpandConstant('{app}\updater\configure-startup.ps1') +
    '" -Action ' + Action + ' -InstallRoot "' + ExpandConstant('{app}') +
    '" -OnlyMatchingTarget',
    '', SW_HIDE, ewWaitUntilTerminated, ResultCode) and (ResultCode = 0);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  MarkerPath: String;
begin
  if CurStep <> ssPostInstall then Exit;
  if WizardIsTaskSelected('startup') then
  begin
    if not ConfigureStartup('Register') then
      SuppressibleMsgBox(
        '로그인 직후 자동 실행 등록에 실패하여 일반 시작프로그램 방식을 유지합니다.' + #13#10 +
        '프로그램 설정의 Windows 시작프로그램에서 등록 정보를 다시 저장해 주세요.',
        mbInformation, MB_OK, IDOK);
  end
  else
    ConfigureStartup('Unregister');
  if WizardSilent then Exit;

  MarkerPath := ExpandConstant('{app}\state\firewall-managed');
  if WizardIsTaskSelected('firewall') then
  begin
    if ConfigureFirewall('Install') then
    begin
      if FileExists(ExpandConstant('{app}\state\firewall.json')) then
        SaveStringToFile(MarkerPath, 'managed', False)
      else
        DeleteFile(MarkerPath);
    end
    else
      SuppressibleMsgBox(
        'Windows 방화벽 자동 허용을 완료하지 못했습니다.' + #13#10 +
        '사이니지 최초 실행 시 Windows 네트워크 허용 확인이 나타날 수 있습니다.',
        mbInformation, MB_OK, IDOK);
  end
  else if FileExists(MarkerPath) then
  begin
    if ConfigureFirewall('Remove') then
      DeleteFile(MarkerPath)
    else
      SuppressibleMsgBox(
        '기존 Windows 방화벽 규칙을 제거하지 못했습니다.',
        mbInformation, MB_OK, IDOK);
  end;
end;

function GetInstallDir(Param: String): String;
var
  PreviousDir: String;
  UninstallKey: String;
begin
  UninstallKey := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{6C95C054-1458-4B4C-9458-1420CA590CA6}_is1';
  if RegQueryStringValue(HKCU, UninstallKey, 'InstallLocation', PreviousDir) and
     DirExists(PreviousDir) then
    Result := RemoveBackslashUnlessRoot(PreviousDir)
  else if RegQueryStringValue(HKLM, UninstallKey, 'InstallLocation', PreviousDir) and
          DirExists(PreviousDir) then
    Result := RemoveBackslashUnlessRoot(PreviousDir)
  else
    Result := ExpandConstant('{localappdata}\Programs\SimpleKiosk');
end;

function HasWebView2At(RootKey: Integer; const SubKey: String): Boolean;
var
  Version: String;
begin
  Result :=
    RegQueryStringValue(RootKey, SubKey, 'pv', Version) and
    (Version <> '') and
    (CompareText(Version, '0.0.0.0') <> 0);
end;

function NeedsWebView2(): Boolean;
var
  RuntimeKey: String;
begin
  RuntimeKey :=
    'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  Result := not (
    HasWebView2At(HKLM32, RuntimeKey) or
    HasWebView2At(HKLM64, RuntimeKey) or
    HasWebView2At(HKCU, RuntimeKey));
end;

procedure InstallVisualCppRuntime();
var
  ResultCode: Integer;
  Redistributable: String;
begin
  Redistributable := ExpandConstant('{tmp}\vc_redist.x64.exe');
  if not Exec(
    Redistributable,
    '/install /quiet /norestart',
    '',
    SW_HIDE,
    ewWaitUntilTerminated,
    ResultCode) then
    RaiseException('Microsoft Visual C++ Runtime 설치 프로그램을 실행하지 못했습니다.');

  if (ResultCode <> 0) and (ResultCode <> 1638) and (ResultCode <> 3010) then
    RaiseException(
      'Microsoft Visual C++ Runtime 설치에 실패했습니다. 종료 코드: ' +
      IntToStr(ResultCode));
end;

procedure InstallWebView2();
var
  ResultCode: Integer;
  Bootstrapper: String;
begin
  Bootstrapper := ExpandConstant('{tmp}\MicrosoftEdgeWebview2Setup.exe');
  if not Exec(
    Bootstrapper,
    '/silent /install',
    '',
    SW_HIDE,
    ewWaitUntilTerminated,
    ResultCode) then
    RaiseException('Microsoft Edge WebView2 Runtime 설치 프로그램을 실행하지 못했습니다.');

  if ResultCode <> 0 then
    RaiseException(
      'Microsoft Edge WebView2 Runtime 설치에 실패했습니다. 종료 코드: ' +
      IntToStr(ResultCode));

  if NeedsWebView2() then
    RaiseException(
      'Microsoft Edge WebView2 Runtime 설치 후에도 Runtime을 확인할 수 없습니다.');
end;

function InitializeUninstall(): Boolean;
begin
  DeleteUserData :=
    SuppressibleMsgBox(
      '{#AppName} 설정과 사용자 파일도 함께 삭제하시겠습니까?' + #13#10 + #13#10 +
      '예: config, media, exdata, themes, fonts, state, stats, logs, diagnostics, backups 삭제' + #13#10 +
      '아니요(권장): 프로그램만 삭제하고 설정과 사용자 파일 보존',
      mbConfirmation,
      MB_YESNO or MB_DEFBUTTON2,
      IDNO) = IDYES;
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  InstallRoot: String;
  FirewallMarker: String;
begin
  if CurUninstallStep = usUninstall then
  begin
    if not ConfigureStartup('Unregister') then
      Log('Could not remove the Windows startup task.');
    FirewallMarker := ExpandConstant('{app}\state\firewall-managed');
    if FileExists(FirewallMarker) then
    begin
      if ConfigureFirewall('Remove') then
        DeleteFile(FirewallMarker)
      else
        SuppressibleMsgBox(
          'Windows 방화벽 규칙을 제거하지 못했습니다.' + #13#10 +
          '관리자 권한으로 제거를 다시 실행해 주십시오.',
          mbInformation, MB_OK, IDOK);
    end;
    Exit;
  end;

  if CurUninstallStep <> usPostUninstall then
    Exit;

  InstallRoot := ExpandConstant('{app}');

  { 자동 업데이트로 추가된 실행 파일과 캐시는 항상 제거한다. }
  DelTree(AddBackslash(InstallRoot) + 'versions', True, True, True);
  DelTree(AddBackslash(InstallRoot) + 'updater', True, True, True);
  DelTree(AddBackslash(InstallRoot) + 'downloads', True, True, True);
  DeleteFile(AddBackslash(InstallRoot) + 'launcher.ps1');
  DeleteFile(AddBackslash(InstallRoot) + 'SimpleKiosk.cmd');
  DeleteFile(AddBackslash(InstallRoot) + '{#LauncherExeName}');
  DeleteFile(AddBackslash(InstallRoot) + 'current.json');

  if DeleteUserData then
  begin
    DelTree(AddBackslash(InstallRoot) + 'config', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'media', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'exdata', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'fonts', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'themes', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'state', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'stats', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'logs', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'diagnostics', True, True, True);
    DelTree(AddBackslash(InstallRoot) + 'backups', True, True, True);
  end;

  { 알 수 없는 파일이 있으면 설치 루트는 안전하게 남긴다. }
  RemoveDir(InstallRoot);
end;
