; Hover's installer: for one user, without administrator rights. Made by installer.ps1.
#define Exe Source + "\Hover.exe"
#define Version GetVersionNumbersString(Exe)

[Setup]
AppId={{6B1C7E0C-7D7B-4B0B-9C1E-5B0E0B4B7F52}
AppName=Hover
AppVersion={#Version}
AppVerName=Hover
AppPublisher=H Company
AppPublisherURL=https://github.com/hcompai/hover
VersionInfoVersion={#Version}
VersionInfoCompany=H Company
VersionInfoDescription=Hover Setup
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\Hover
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
DisableWelcomePage=yes
DisableFinishedPage=yes
; Windows 10 2004: the first that can leave a window out of screenshots.
MinVersion=10.0.19041
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
OutputBaseFilename=Hover-Setup-{#Arch}
OutputDir={#Output}
SetupIconFile={#Icon}
UninstallDisplayIcon={app}\Hover.exe
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
CloseApplications=no
SetupMutex=HCompany.Hover.Setup
#ifdef Signs
SignTool=hover
SignedUninstaller=yes
#endif

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[InstallDelete]
; What an older version had and this one does not.
Type: files; Name: "{app}\*.dll"

[Icons]
Name: "{userprograms}\Hover"; Filename: "{app}\Hover.exe"; AppUserModelID: "HCompany.Hover"

[Registry]
Root: HKCU; Subkey: "Software\Classes\hover"; ValueType: string; ValueData: "URL:Hover"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\hover"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\hover\DefaultIcon"; ValueType: string; ValueData: "{app}\Hover.exe,0"
Root: HKCU; Subkey: "Software\Classes\hover\shell\open\command"; ValueType: string; ValueData: """{app}\Hover.exe"" --link ""%1"""

[Run]
Filename: "{app}\Hover.exe"; Flags: nowait; Check: Opens

[UninstallRun]
; Ends Hover, then deletes its keys, settings, logs and voice model.
Filename: "{app}\Hover.exe"; Parameters: "--erase"; Flags: waituntilterminated; RunOnceId: "erase"

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
function FindWindowW(ClassName, Title: String): HWND; external 'FindWindowW@user32.dll stdcall';
function PostMessageW(Window: HWND; Message: UINT; W, L: Longint): Boolean; external 'PostMessageW@user32.dll stdcall';

{ An update installed as Hover quits leaves it closed. }
function Opens: Boolean;
begin
  Result := (not WizardSilent) or (ExpandConstant('{param:REOPEN|0}') = '1');
end;

{ A program that has just ended keeps its files for a moment. }
function IsFree(Name: String): Boolean;
var
  Stream: TFileStream;
begin
  Name := ExpandConstant('{app}\') + Name;
  Result := not FileExists(Name);
  if Result then Exit;
  try
    Stream := TFileStream.Create(Name, fmOpenReadWrite or fmShareExclusive);
    Stream.Free;
    Result := True;
  except
  end;
end;

{ Hover may run, or be on its way out to let this update in. }
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  I: Integer;
begin
  for I := 0 to 150 do
  begin
    if not CheckForMutexes('Local\HCompany.Hover') and IsFree('Hover.exe') and IsFree('HoverSandbox.exe') and IsFree('_FoundationICU.dll') and
      IsFree('swiftCore.dll') and IsFree('onnxruntime.dll') then Exit;
    if I = 10 then PostMessageW(FindWindowW('HoverHeart', ''), $0010, 0, 0);
    Sleep(200);
  end;
  Result := 'Hover is still open. Quit it, then try again.';
end;
