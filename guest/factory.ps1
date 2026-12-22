# Run only in audit mode of the dedicated, credential-free reference clone.
$ErrorActionPreference = 'Stop'
$root = 'C:\factory'
if (([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -notmatch '-500$') -or -not (Test-Path "$root\WINARM-FACTORY.ID") -or (Test-Path C:\Users\dev)) { throw 'Not the dedicated audit reference' }
if (Test-Path "$root\ready-to-seal.txt") { throw 'Already validated; inspect Sysprep state before retry' }
Start-Transcript -Path "$root\factory.log" -Append
function RunChecked([string]$Exe,[string[]]$Arguments) {
    $result = & $Exe @Arguments 2>&1
    $code = $LASTEXITCODE
    $result | Out-Host
    if ($code -ne 0) { throw "$Exe exit $code (if reboot required, stop and inspect)" }
    return (($result | Out-String) -replace "`0",'')
}
function AssertNoPending {
    if ((Test-Path "$env:windir\WinSxS\pending.xml") -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or @(Get-WindowsPackage -Online | Where-Object PackageState -in 'InstallPending','UninstallPending').Count) { throw 'Pending CBS transaction; do not generalize or capture' }
}
try {
    AssertNoPending
    $installer = "$root\webview2.exe"
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $installer).Hash
    if ($hash -ne (Get-Content "$root\installer.sha256" -Raw).Trim()) { throw 'Installer hash mismatch' }
    $sig = Get-AuthenticodeSignature -FilePath $installer
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') { throw "Microsoft signature validation failed: $($sig.Status)" }
    $pi = New-Object System.Diagnostics.ProcessStartInfo
    $pi.FileName = $installer; $pi.Arguments = '/silent /install'; $pi.UseShellExecute = $false
    $proc = [System.Diagnostics.Process]::Start($pi)
    try { $proc.WaitForExit(); if ($proc.ExitCode -ne 0) { throw "WebView2 installer exit $($proc.ExitCode)" } } finally { $proc.Dispose() }
    $web = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object DisplayName -eq 'Microsoft Edge WebView2 Runtime')
    if ($web.Count -ne 1 -or $web[0].DisplayVersion -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'WebView2 registration not verified' }
    $version = [string]$web[0].DisplayVersion
    $exe = Join-Path ${env:ProgramFiles(x86)} "Microsoft\EdgeWebView\Application\$version\msedgewebview2.exe"
    if (-not (Test-Path $exe)) { throw 'WebView2 executable not found' }
    $reader = [System.IO.BinaryReader]::new([System.IO.File]::OpenRead($exe))
    try {
        if ($reader.ReadUInt16() -ne 0x5a4d) { throw 'Not a PE executable' }
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550) { throw 'Invalid PE signature' }
        $machine = $reader.ReadUInt16()
        if ($machine -notin @(0xaa64,0xa64e,0xa641)) { throw "WebView2 executable not ARM64 family: $machine" }
    } finally { $reader.Dispose() }
    Write-Host "WebView2 installed: $version; installer SHA256: $hash"
    # Keep installer for retry on this scratch disk; capture exclusion removes it from WIM.
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\finish.ps1" -Factory
    if ($LASTEXITCODE -ne 0) { throw 'Finalizer failed; see finish.log' }
    $report = Get-Content "$env:ProgramData\WinArm\runtime\runtime.json" -Raw | ConvertFrom-Json
    if (@($report.failures).Count -or $report.pagefile -or $report.hiberfile -or $report.swapfile -or $report.winreSystem -or $report.winreRecovery -or @($report.activePagefiles).Count) { throw 'Finalization postconditions failed' }
    AssertNoPending
    $before = (Get-Volume -DriveLetter C).SizeRemaining
    RunChecked dism.exe @('/English','/Online','/Cleanup-Image','/StartComponentCleanup','/ResetBase') | Out-Null
    AssertNoPending
    $after = (Get-Volume -DriveLetter C).SizeRemaining
    $health = RunChecked dism.exe @('/English','/Online','/Cleanup-Image','/ScanHealth')
    if ($health -notmatch 'No component store corruption detected') { throw 'ScanHealth did not prove clean component store' }
    $sfc = RunChecked sfc.exe @('/verifyonly')
    if ($sfc -notmatch 'did not find any integrity violations') { throw 'SFC did not prove clean protected files' }
    AssertNoPending
    # Supported OS update policy; the guest remains usable with ordinary Internet after deployment.
    $policy='HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    New-Item $policy -Force | Out-Null
    New-ItemProperty $policy -Name NoAutoUpdate -PropertyType DWord -Value 1 -Force | Out-Null
    if (Get-ChildItem "$env:ProgramData\ssh" -Filter 'ssh_host_*_key' -ErrorAction SilentlyContinue) { throw 'Host keys present; not safe to generalize this reference' }
    @("webview2=$version","installerSha256=$hash","freeBeforeResetBase=$before","freeAfterResetBase=$after","health=clean","sfc=clean") | Set-Content "$root\ready-to-seal.txt" -Encoding ascii
} finally { Stop-Transcript }
# Never boot this clone again after successful generalization; capture from PE.
& "$env:windir\System32\Sysprep\Sysprep.exe" /generalize /oobe /shutdown /quiet
