; Yuyue (语阅) Windows Setup Script — Inno Setup 6 (UTF-8 with BOM)
; Build via: .\windows\package-release.ps1 -Version 0.1.0 -BuildNumber 1 -BuildInstaller

#ifndef MyAppVersion
  #define MyAppVersion "0.1.7"
#endif
#ifndef MyBuildNumber
  #define MyBuildNumber "9"
#endif
#ifndef MyArch
  #define MyArch "x64"
#endif
#ifndef StageDir
  #define StageDir "dist\Yuyue-0.1.7-windows-x64"
#endif
#ifndef OutDir
  #define OutDir "dist"
#endif

[Setup]
AppId={{9A6B5C2E-7D41-4F8B-A123-7C8E91F02B44}
AppName={cm:AppName}
AppVerName={cm:AppName} {#MyAppVersion}
AppVersion={#MyAppVersion}
VersionInfoVersion={#MyAppVersion}.{#MyBuildNumber}
VersionInfoProductName=Yuyue
VersionInfoDescription=Yuyue Setup
VersionInfoCompany=Yuyue
AppPublisher=Yuyue
AppPublisherURL=https://github.com/inokoru/yuyue
AppSupportURL=https://github.com/inokoru/yuyue/issues
DefaultDirName={autopf}\Yuyue
DefaultGroupName={cm:AppName}
UninstallDisplayName={cm:AppName}
AllowNoIcons=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
LanguageDetectionMethod=uilanguage
ShowLanguageDialog=auto
UsePreviousLanguage=no
OutputDir={#OutDir}
OutputBaseFilename=Yuyue-{#MyAppVersion}-windows-{#MyArch}-Setup
SetupIconFile=Yuyue\Assets\AppIcon.ico
UninstallDisplayIcon={app}\Yuyue.exe
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
ChangesAssociations=yes
#if MyArch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
MinVersion=10.0.17763
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "Languages\ChineseSimplified.isl"
Name: "chinesetraditional"; MessagesFile: "Languages\ChineseTraditional.isl"

[CustomMessages]
; English
english.AppName=Yuyue
english.UninstallApp=Uninstall Yuyue
english.LaunchApp=Launch Yuyue
english.GroupShortcuts=Shortcuts:
english.TaskDesktopIcon=Create a desktop shortcut
english.GroupFileAssoc=File associations:
english.TaskAssocEpub=Register .epub ebooks
english.TaskAssocMobi=Register .mobi / .azw3 ebooks
english.TaskAssocPdf=Add to "Open with" for .pdf
english.TaskAssocM4b=Register .m4b audiobooks
english.FileTypeBook=Yuyue E-book
english.FileTypeEpub=EPUB E-book
english.FileTypeMobi=Kindle E-book
english.FileTypePdf=PDF Document
english.FileTypeM4b=M4B Audiobook
english.FileTypeTxt=TXT Text Book
english.FileTypeMd=Markdown Document
english.FileTypeSnapshot=Yuyue Library Snapshot
english.WebView2MissingPrompt=The system reading component (Microsoft Edge WebView2) was not detected (preinstalled on Windows 11; some Windows 10 systems require a one-time install).%nOpen the official Microsoft download page now?

; Simplified Chinese
chinesesimplified.AppName=语阅
chinesesimplified.UninstallApp=卸载语阅
chinesesimplified.LaunchApp=启动语阅
chinesesimplified.GroupShortcuts=快捷方式：
chinesesimplified.TaskDesktopIcon=创建桌面快捷方式
chinesesimplified.GroupFileAssoc=文件关联：
chinesesimplified.TaskAssocEpub=关联 .epub 电子书文件
chinesesimplified.TaskAssocMobi=关联 .mobi / .azw3 电子书文件
chinesesimplified.TaskAssocPdf=在「打开方式」中添加 .pdf 支持
chinesesimplified.TaskAssocM4b=关联 .m4b 有声书文件
chinesesimplified.FileTypeBook=语阅电子书
chinesesimplified.FileTypeEpub=EPUB 电子书
chinesesimplified.FileTypeMobi=Kindle 电子书
chinesesimplified.FileTypePdf=PDF 文档
chinesesimplified.FileTypeM4b=M4B 有声书
chinesesimplified.FileTypeTxt=TXT 文本书
chinesesimplified.FileTypeMd=Markdown 文档
chinesesimplified.FileTypeSnapshot=语阅书库快照
chinesesimplified.WebView2MissingPrompt=未检测到系统阅读组件（Microsoft Edge WebView2，Windows 11 默认已自带，部分 Windows 10 需安装一次）。%n是否立即打开微软官方页面下载安装？

; Traditional Chinese
chinesetraditional.AppName=語閱
chinesetraditional.UninstallApp=解除安裝語閱
chinesetraditional.LaunchApp=啟動語閱
chinesetraditional.GroupShortcuts=捷徑：
chinesetraditional.TaskDesktopIcon=建立桌面捷徑
chinesetraditional.GroupFileAssoc=檔案關聯：
chinesetraditional.TaskAssocEpub=關聯 .epub 電子書檔案
chinesetraditional.TaskAssocMobi=關聯 .mobi / .azw3 電子書檔案
chinesetraditional.TaskAssocPdf=在「開啟檔案」中加入 .pdf 支援
chinesetraditional.TaskAssocM4b=關聯 .m4b 有聲書檔案
chinesetraditional.FileTypeBook=語閱電子書
chinesetraditional.FileTypeEpub=EPUB 電子書
chinesetraditional.FileTypeMobi=Kindle 電子書
chinesetraditional.FileTypePdf=PDF 文件
chinesetraditional.FileTypeM4b=M4B 有聲書
chinesetraditional.FileTypeTxt=TXT 純文字書
chinesetraditional.FileTypeMd=Markdown 文件
chinesetraditional.FileTypeSnapshot=語閱書庫快照
chinesetraditional.WebView2MissingPrompt=未偵測到系統閱讀元件（Microsoft Edge WebView2，Windows 11 預設已內建，部分 Windows 10 需安裝一次）。%n是否立即開啟微軟官方頁面下載安裝？

[Tasks]
Name: "desktopicon"; Description: "{cm:TaskDesktopIcon}"; GroupDescription: "{cm:GroupShortcuts}"
Name: "assoc_epub"; Description: "{cm:TaskAssocEpub}"; GroupDescription: "{cm:GroupFileAssoc}"
Name: "assoc_mobi"; Description: "{cm:TaskAssocMobi}"; GroupDescription: "{cm:GroupFileAssoc}"
Name: "assoc_pdf"; Description: "{cm:TaskAssocPdf}"; GroupDescription: "{cm:GroupFileAssoc}"; Flags: unchecked
Name: "assoc_m4b"; Description: "{cm:TaskAssocM4b}"; GroupDescription: "{cm:GroupFileAssoc}"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{cm:AppName}"; Filename: "{app}\Yuyue.exe"
Name: "{group}\{cm:UninstallApp}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{cm:AppName}"; Filename: "{app}\Yuyue.exe"; Tasks: desktopicon

[Registry]
; URL protocol yuyue:// (deep links & callbacks)
Root: HKA; Subkey: "Software\Classes\yuyue"; ValueType: string; ValueName: ""; ValueData: "URL:Yuyue Protocol"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\yuyue"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\yuyue\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

; File associations (.epub / .mobi / .azw3 / .pdf / .m4b / .md / .txt / .yuyue) — dedicated document icons, never app logo
Root: HKA; Subkey: "Software\Classes\Yuyue.Book"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeBook}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.Book\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-doc.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.Book\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.EPUB"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeEpub}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.EPUB\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-epub.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.EPUB\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.MOBI"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeMobi}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.MOBI\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-mobi.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.MOBI\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.PDF"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypePdf}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.PDF\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-pdf.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.PDF\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.M4B"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeM4b}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.M4B\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-audio.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.M4B\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.TXT"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeTxt}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.TXT\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-txt.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.TXT\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.MD"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeMd}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.MD\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-md.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.MD\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\Yuyue.Snapshot"; ValueType: string; ValueName: ""; ValueData: "{cm:FileTypeSnapshot}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Yuyue.Snapshot\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\Assets\FileIcons\book-yuyue.ico"",0"
Root: HKA; Subkey: "Software\Classes\Yuyue.Snapshot\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\Yuyue.exe"" ""%1"""

Root: HKA; Subkey: "Software\Classes\.epub\OpenWithProgids"; ValueType: string; ValueName: "Yuyue.EPUB"; ValueData: ""; Tasks: assoc_epub; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.mobi\OpenWithProgids"; ValueType: string; ValueName: "Yuyue.MOBI"; ValueData: ""; Tasks: assoc_mobi; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.azw3\OpenWithProgids"; ValueType: string; ValueName: "Yuyue.MOBI"; ValueData: ""; Tasks: assoc_mobi; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueType: string; ValueName: "Yuyue.PDF"; ValueData: ""; Tasks: assoc_pdf; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.m4b\OpenWithProgids"; ValueType: string; ValueName: "Yuyue.M4B"; ValueData: ""; Tasks: assoc_m4b; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.yuyue\OpenWithProgids"; ValueType: string; ValueName: "Yuyue.Snapshot"; ValueData: ""; Flags: uninsdeletevalue

[Run]
Filename: "{app}\Yuyue.exe"; Description: "{cm:LaunchApp}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\Yuyue.exe"; Flags: nowait postinstall skipifnotsilent; Check: WantsSilentRelaunch

[Code]
function WantsSilentRelaunch(): Boolean;
begin
  Result := ExpandConstant('{param:RELAUNCH|0}') = '1';
end;

function IsWebView2Installed(): Boolean;
var
  Ver: String;
begin
  Result :=
    (RegQueryStringValue(HKLM, 'SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Ver) and (Ver <> '') and (Ver <> '0.0.0.0')) or
    (RegQueryStringValue(HKLM, 'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Ver) and (Ver <> '') and (Ver <> '0.0.0.0')) or
    (RegQueryStringValue(HKCU, 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}', 'pv', Ver) and (Ver <> '') and (Ver <> '0.0.0.0'));
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  ErrCode: Integer;
begin
  if (CurStep = ssPostInstall) and (not WizardSilent) and (not IsWebView2Installed()) then
  begin
    if MsgBox(CustomMessage('WebView2MissingPrompt'), mbConfirmation, MB_YESNO) = IDYES then
    begin
      ShellExec('open', 'https://go.microsoft.com/fwlink/p/?LinkId=2124703', '', '', SW_SHOWNORMAL, ewNoWait, ErrCode);
    end;
  end;
end;
