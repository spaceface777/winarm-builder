# Turns a Windows 11 IoT Enterprise LTSC 2024 ARM64 ISO into a patched, slimmed, bootable VHDX.
param([Parameter(Mandatory)][string]$Iso, [Parameter(Mandatory)][string]$VirtioIso,
      [Parameter(Mandatory)][string]$SshMsi, [Parameter(Mandatory)][string]$AuthorizedKeys,
      [Parameter(Mandatory)][string]$Wimlib, [Parameter(Mandatory)][string]$Vhdx)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
function MountIso([string]$Path) { "$((Mount-DiskImage $Path -PassThru | Get-Volume).DriveLetter):" }

'== Mount the Windows image'
Copy-Item "$(MountIso $Iso)\sources\install.wim" install.wim
Dismount-DiskImage $Iso | Out-Null
Set-ItemProperty install.wim IsReadOnly $false
$index = (Get-WindowsImage -ImagePath install.wim | Where-Object ImageName -match 'IoT Enterprise LTSC' | Select-Object -First 1).ImageIndex
$mount = (New-Item mount -ItemType Directory).FullName
Mount-WindowsImage -ImagePath install.wim -Index $index -Path $mount | Out-Null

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
    if ($update.Title -match '\((26100\.\d+)\)') { $build = $Matches[1] }
    $dir = (New-Item "updates" -ItemType Directory -Force).FullName
    Save-MSCatalogUpdate $update -Destination $dir -DownloadAll
    # DISM picks up any checkpoint updates sitting next to the target.
    $kb = [regex]::Match($update.Title, 'KB\d+').Value
    Add-WindowsPackage -Path $mount -PackagePath (Get-Item "$dir\*$kb*").FullName | Out-Null
    Remove-Item $dir -Recurse
}

'== Remove components'
$capabilities = 'Hello.Face', 'Language.Handwriting', 'Language.OCR', 'Language.Speech', 'Language.TextToSpeech',
    'MathRecognizer', 'Microsoft.Wallpapers.Extended', 'Print.Management.Console', 'Microsoft.Windows.MSPaint',
    'Microsoft.Windows.SnippingTool', 'Microsoft.Windows.PowerShell.ISE', 'App.StepsRecorder'
Get-WindowsCapability -Path $mount | Where-Object { $_.State -eq 'Installed' -and $_.Name -match "^($($capabilities -replace '\.', '\.' -join '|'))[.~]" } |
    ForEach-Object { $_.Name; Remove-WindowsCapability -Path $mount -Name $_.Name | Out-Null }
$features = 'Printing-PrintToPDFServices-Features', 'Printing-XPSServices-Features', 'Printing-Foundation-Features',
    'SearchEngine-Client-Package', 'Windows-Defender-Default-Definitions'
Get-WindowsOptionalFeature -Path $mount | Where-Object { $_.State -eq 'Enabled' -and $_.FeatureName -in $features } |
    ForEach-Object { $_.FeatureName; Disable-WindowsOptionalFeature -Path $mount -FeatureName $_.FeatureName -Remove | Out-Null }
# https://learn.microsoft.com/windows/iot/iot-enterprise/optimize/removable-packages
foreach ($package in 'BioEnrollment-UX', 'Printer-Drivers', 'Printing-PremiumTools', 'RecoveryDrive', 'ScreenSavers-3D', 'Shell-Wallpaper-Common') {
    dism /English /Image:$mount /Disable-Feature /FeatureName:Microsoft-Windows-$package /PackageName:@Package
}
dism /English /Image:$mount /Remove-EdgeBrowser # WebView2 stays.
Remove-Item $mount\Windows\System32\Recovery\Winre.wim -Force
Repair-WindowsImage -Path $mount -StartComponentCleanup -ResetBase | Out-Null
# ResetBase leaves the cumulative update that the new one replaced (about 1 GB) as a staged package.
# Leave other staged packages alone: removing an optional component's old version uninstalls the component.
$installed = (Get-WindowsPackage -Path $mount | Where-Object PackageState -eq 'Installed').PackageName
Get-WindowsPackage -Path $mount | Where-Object { $_.PackageState -eq 'Staged' -and $_.PackageName -like 'Package_for_RollupFix~*' } |
    ForEach-Object { $_.PackageName; Remove-WindowsPackage -Path $mount -PackageName $_.PackageName | Out-Null }
$kept = (Get-WindowsPackage -Path $mount | Where-Object PackageState -eq 'Installed').PackageName
$lost = $installed | Where-Object { $_ -notin $kept }
if ($lost) { throw "Cleanup uninstalled: $lost" }
$health = (Repair-WindowsImage -Path $mount -ScanHealth).ImageHealthState
if ($health -ne 'Healthy') { throw "Component store is $health" }
Repair-WindowsImage -Path $mount -StartComponentCleanup -ResetBase | Out-Null # The scan leaves temporary files.

'== Configure'
Add-WindowsDriver -Path $mount -Driver "$(MountIso $VirtioIso)\NetKVM\w11\ARM64" | Out-Null
reg load HKLM\IMAGE $mount\Windows\System32\config\SYSTEM
reg import image\system.reg
reg unload HKLM\IMAGE
New-Item $mount\Windows\Panther, $mount\Windows\Setup\Scripts, $mount\ProgramData\ssh -ItemType Directory -Force | Out-Null
Copy-Item image\unattend.xml $mount\Windows\Panther\
Copy-Item image\SetupComplete.cmd $mount\Windows\Setup\Scripts\
Copy-Item image\sshd_config $mount\ProgramData\ssh\
Copy-Item $SshMsi $mount\Windows\Setup\Scripts\openssh.msi
Copy-Item $AuthorizedKeys $mount\ProgramData\ssh\administrators_authorized_keys
Dismount-WindowsImage -Path $mount -Save | Out-Null

'== Image the disk'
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
& $Wimlib apply install.wim $index W:\ --compact=lzx
bcdboot W:\Windows /s S: /f UEFI
"select vdisk file=`"$Vhdx`"`ndetach vdisk" | diskpart
"== Built $build"
if ($env:GITHUB_OUTPUT) { "build=$build" >> $env:GITHUB_OUTPUT }
