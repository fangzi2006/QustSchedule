[Setup]

; 青科课表通 · Windows 安装程序（Inno Setup 6）
;
; 用法（在仓库根目录执行，先构建 Windows 版）：
;   flutter build windows --release --dart-define=qust.no_android_ui=true --obfuscate --split-debug-info=build/debug-info/windows
;   iscc /DAppVersion=1.1.2 windows\packaging\setup.iss
;
; 产物：build\windows\installer\QustSchedule_v1.1.2-windows-x64-setup.exe
;
; 注意：
; - 本文件必须保存为 UTF-8（带 BOM），否则里面的中文会乱码。
; - AppVersion 需显式传入（CI 从 pubspec 注入）；本地出包请手动传 /DAppVersion=。
; - 简体中文语言包缺失时脚本会自动退回英文界面（无需手动改），CI 环境无需担心。
; - 不要把 qustschedule.exe 改名：Windows 的数据目录按可执行文件名派生，
;   改名后已保存的账号密码会读不到（表现为要重新登录）。exe 名不变、只改显示名。

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#define DashPos Pos("-", AppVersion)
#if DashPos > 0
  #define AppNumericVersion Copy(AppVersion, 1, DashPos - 1)
#else
  #define AppNumericVersion AppVersion
#endif

#define MyAppName "青科课表通"
#define MyAppExeName "qustschedule.exe"
#define MyAppPublisher "com.fangzi.qustschedule"
#define MyBuildDir "..\..\build\windows\x64\runner\Release"

; AppId 必须固定不变，否则升级时会装成两份而不是覆盖
AppId={{A7F3E2D1-6B4C-4E8A-9D52-1C3B5E7F9A24}
AppMutex=Local\com.fangzi.qustschedule.SingleInstance
AppName={#MyAppName}
AppVersion={#AppVersion}
AppVerName={#MyAppName} {#AppVersion}
AppPublisher={#MyAppPublisher}
VersionInfoVersion={#AppNumericVersion}
; 装到当前用户目录，不需要管理员权限（免 UAC 弹窗）
DefaultDirName={localappdata}\Programs\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
DisableReadyPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\build\windows\installer
OutputBaseFilename=QustSchedule_v{#AppVersion}-windows-x64-setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

; 优先用简体中文；若编译器目录里没有 ChineseSimplified.isl（极少数精简环境），自动退回英文，保证编译不失败。
#if FileExists(CompilerPath + '\Languages\ChineseSimplified.isl')
[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#else
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加图标:"; Flags: unchecked

[Files]
Source: "{#MyBuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "立即启动 {#MyAppName}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\{#MyAppExeName}"; Flags: nowait skipifnotsilent; Check: ShouldAutoStart

[Code]
const
  // VS 2022 17.10 (14.40) 起 STL std::mutex ABI 变更，旧版运行库（如 14.38）会导致启动闪退
  VCREDIST_REG_SUBKEY = 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64';
  MIN_VCREDIST_MAJOR = 14;
  MIN_VCREDIST_MINOR = 40;
  MIN_VCREDIST_BLD = 33810;

function ShouldAutoStart(): Boolean;
begin
  Result := (ExpandConstant('{param:AUTOSTART|0}') = '1');
end;

// 校验指定注册表视图下 VC++ x64 运行库是否已安装且满足 14.40.33810+ ABI 要求
function IsVCRedistSatisfiedInRoot(RootKey: Integer): Boolean;
var
  Installed, Major, Minor, Bld: Cardinal;
begin
  Result := False;
  if not RegQueryDWordValue(RootKey, VCREDIST_REG_SUBKEY, 'Installed', Installed) then
    Exit;
  if Installed <> 1 then
    Exit;
  if not RegQueryDWordValue(RootKey, VCREDIST_REG_SUBKEY, 'Major', Major) then
    Exit;
  if not RegQueryDWordValue(RootKey, VCREDIST_REG_SUBKEY, 'Minor', Minor) then
    Exit;
  if not RegQueryDWordValue(RootKey, VCREDIST_REG_SUBKEY, 'Bld', Bld) then
    Exit;

  if Major > MIN_VCREDIST_MAJOR then
    Result := True
  else if Major = MIN_VCREDIST_MAJOR then
  begin
    if Minor > MIN_VCREDIST_MINOR then
      Result := True
    else if (Minor = MIN_VCREDIST_MINOR) and (Bld >= MIN_VCREDIST_BLD) then
      Result := True;
  end;
end;

// VC++ 2015-2022 x64 运行库检测：缺库或版本过旧（< 14.40.33810）时程序可能无法启动或闪退
function IsVCRedistInstalled(): Boolean;
begin
  // 先查 64 位注册表视图，再补查 32 位视图（WOW6432Node）
  Result := IsVCRedistSatisfiedInRoot(HKEY_LOCAL_MACHINE_64) or
            IsVCRedistSatisfiedInRoot(HKEY_LOCAL_MACHINE_32);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  ErrorCode: Integer;
begin
  // 装完再提示：不阻断安装，只提醒去装/升级运行库（静默升级跳过交互弹窗）
  if (CurStep = ssPostInstall) and (not WizardSilent()) and (not IsVCRedistInstalled()) then
  begin
    if MsgBox('未检测到满足要求的 VC++ 2015-2022 运行库（x64，需 14.40+），青科课表通可能无法启动或闪退。' + #13#10 + #13#10 +
              '是否现在打开微软官方下载页获取最新版 vc_redist.x64.exe？',
              mbConfirmation, MB_YESNO) = IDYES then
    begin
      ShellExec('open', 'https://aka.ms/vs/17/release/vc_redist.x64.exe', '', '',
                SW_SHOWNORMAL, ewNoWait, ErrorCode);
    end;
  end;
end;
