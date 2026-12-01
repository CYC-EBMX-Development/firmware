[Setup]
AppId={{935D5E04-49B6-4D9A-92E2-B5CB11E3248A}
AppName=CYC Firmware Tool
AppVersion={#AppVersion}
AppPublisher=CYC
VersionInfoVersion={#NumericVersion}
DefaultDirName={localappdata}\Programs\CYC\Firmware Tool
DefaultGroupName=CYC Firmware Tool
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0
OutputDir={#OutputDirectory}
OutputBaseFilename={#InstallerName}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\firmware_tool.exe
WizardStyle=modern
Compression=lzma2
SolidCompression=yes

[Files]
Source: "{#PayloadDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{group}\CYC Firmware Tool"; Filename: "{app}\firmware_tool.exe"; WorkingDir: "{app}"
