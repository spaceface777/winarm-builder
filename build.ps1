# Turns a Windows 11 IoT Enterprise LTSC 2024 ARM64 ISO into a patched, slimmed, bootable VHDX.
param([Parameter(Mandatory)][string]$Iso, [Parameter(Mandatory)][string]$VirtioIso,
      [Parameter(Mandatory)][string]$SshMsi, [Parameter(Mandatory)][string]$AuthorizedKeys,
      [Parameter(Mandatory)][string]$Vhdx)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function MountIso([string]$Path) { "$((Mount-DiskImage $Path -PassThru | Get-Volume).DriveLetter):" }

'== Create the disk and apply Windows'
@"
create vdisk file="$Vhdx" maximum=65536 type=expandable
attach vdisk
convert gpt
create partition efi size=260
format quick fs=fat32
assign letter=S
create partition msr size=16
create partition primary
format quick fs=ntfs label=Windows
assign letter=W
"@ | diskpart
$wim = "$(MountIso $Iso)\sources\install.wim"
$index = (Get-WindowsImage -ImagePath $wim | Where-Object ImageName -match 'IoT Enterprise LTSC' | Select-Object -First 1).ImageIndex
Expand-WindowsImage -ImagePath $wim -Index $index -ApplyPath W:\ | Out-Null
Dismount-DiskImage $Iso | Out-Null

'== Install updates'
Install-Module MSCatalogLTS -Force
$updates = @(
    # Minimum level Microsoft requires before any current cumulative update.
    'KB5060842 24H2 arm64'
    'Cumulative Update for Windows 11, version 24H2 for arm64-based Systems'
    'Cumulative Update for .NET Framework 3.5 and 4.8.1 for Windows 11, version 24H2 for arm64'
)
foreach ($search in $updates) {
    $update = Get-MSCatalogUpdate -Search $search -GetFramework:($search -match '\.NET') | Where-Object Title -match '24H2 for arm64' | Select-Object -First 1
    if (-not $update) { throw "No update found for: $search" }
    $update.Title
    $dir = (New-Item "updates" -ItemType Directory -Force).FullName
    Save-MSCatalogUpdate $update -Destination $dir -DownloadAll
    # DISM picks up any checkpoint updates sitting next to the target.
    $kb = [regex]::Match($update.Title, 'KB\d+').Value
    Add-WindowsPackage -Path W:\ -PackagePath (Get-Item "$dir\*$kb*").FullName | Out-Null
    Remove-Item $dir -Recurse
}

'== Remove components'
$capabilities = 'Hello.Face', 'Language.Handwriting', 'Language.OCR', 'Language.Speech', 'Language.TextToSpeech',
    'MathRecognizer', 'Microsoft.Wallpapers.Extended', 'Print.Management.Console', 'Microsoft.Windows.MSPaint',
    'Microsoft.Windows.SnippingTool', 'Microsoft.Windows.PowerShell.ISE', 'App.StepsRecorder'
Get-WindowsCapability -Path W:\ | Where-Object { $_.State -eq 'Installed' -and $_.Name -match "^($($capabilities -replace '\.', '\.' -join '|'))[.~]" } |
    ForEach-Object { $_.Name; Remove-WindowsCapability -Path W:\ -Name $_.Name | Out-Null }
$features = 'Printing-PrintToPDFServices-Features', 'Printing-XPSServices-Features', 'Printing-Foundation-Features',
    'SearchEngine-Client-Package', 'Windows-Defender-Default-Definitions'
Get-WindowsOptionalFeature -Path W:\ | Where-Object { $_.State -eq 'Enabled' -and $_.FeatureName -in $features } |
    ForEach-Object { $_.FeatureName; Disable-WindowsOptionalFeature -Path W:\ -FeatureName $_.FeatureName -Remove | Out-Null }
# https://learn.microsoft.com/windows/iot/iot-enterprise/optimize/removable-packages
foreach ($package in 'BioEnrollment-UX', 'Printer-Drivers', 'Printing-PremiumTools', 'RecoveryDrive', 'ScreenSavers-3D', 'Shell-Wallpaper-Common') {
    dism /English /Image:W:\ /Disable-Feature /FeatureName:Microsoft-Windows-$package /PackageName:@Package
}
Remove-Item W:\Windows\System32\Recovery\Winre.wim -Force
Repair-WindowsImage -Path W:\ -StartComponentCleanup -ResetBase | Out-Null
$health = (Repair-WindowsImage -Path W:\ -ScanHealth).ImageHealthState
if ($health -ne 'Healthy') { throw "Component store is $health" }

'== Configure'
Add-WindowsDriver -Path W:\ -Driver "$(MountIso $VirtioIso)\NetKVM\w11\ARM64" | Out-Null
reg load HKLM\IMAGE W:\Windows\System32\config\SYSTEM
reg import image\system.reg
reg unload HKLM\IMAGE
New-Item W:\Windows\Panther, W:\Windows\Setup\Scripts, W:\ProgramData\ssh -ItemType Directory -Force | Out-Null
Copy-Item image\unattend.xml W:\Windows\Panther\
Copy-Item image\SetupComplete.cmd W:\Windows\Setup\Scripts\
Copy-Item $SshMsi W:\Windows\Setup\Scripts\openssh.msi
Copy-Item $AuthorizedKeys W:\ProgramData\ssh\administrators_authorized_keys
bcdboot W:\Windows /s S: /f UEFI

$build = (Get-ItemProperty W:\Windows\System32\ntoskrnl.exe).VersionInfo.ProductVersion
Optimize-Volume -DriveLetter W -ReTrim
"select vdisk file=`"$Vhdx`"`ndetach vdisk" | diskpart
"== Built $build"
if ($env:GITHUB_OUTPUT) { "build=$build" >> $env:GITHUB_OUTPUT }
