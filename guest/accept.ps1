# English en-US Windows, elevated SSH. Read-only validation except optional supported CBS cleanup.
param([switch]$Cleanup,[string]$RuntimeDir = "$env:WINDIR\Setup\Scripts\WinArmRuntime")
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:ProgramData 'WinArm\runtime'
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$reportPath = Join-Path $dir 'accept.json'
Remove-Item -LiteralPath $reportPath -Force -ErrorAction SilentlyContinue
Start-Transcript -Path (Join-Path $dir 'accept.log') -Force
$checks = [ordered]@{}
function Check([string]$Label,[scriptblock]$Body) {
    try { & $Body; $checks[$Label] = 'passed' }
    catch { $checks[$Label] = [string]$_.Exception.Message; Write-Warning "${Label}: $_" }
}
function RunNative([string]$Exe,[string[]]$Argv,[string]$Expected='') {
    $lines = & $Exe @Argv 2>&1
    $rc = $LASTEXITCODE
    $message = ($lines -join "`n") -replace "`0",''
    Write-Host $message
    if ($rc -ne 0) { throw "$Exe exit code $rc (reboot/review if required)" }
    if ($Expected -and $message -notmatch $Expected) { throw "$Exe did not report the expected clean state" }
}
function Used { $v = Get-Volume -DriveLetter ($env:SystemDrive.TrimEnd(':')); [long]($v.Size - $v.SizeRemaining) }
$before = $null; $afterCleanup = $null; $after = $null
try {
    $before = Used
    Check 'setupComplete' {
        $s = Get-ItemProperty HKLM:\SYSTEM\Setup
        if ($s.OOBEInProgress -or $s.SystemSetupInProgress) { throw 'Setup incomplete' }
    }
    Check 'noPendingServicing' {
        if (Test-Path "$env:WINDIR\WinSxS\pending.xml") { throw 'pending.xml present' }
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { throw 'CBS reboot pending' }
        if (@(Get-WindowsPackage -Online | Where-Object { $_.PackageState -match 'Pending' }).Count) { throw 'Pending packages' }
    }
    if ($Cleanup) {
        if ($checks.setupComplete -ne 'passed' -or $checks.noPendingServicing -ne 'passed') { $checks.cleanup = 'blocked: setup or servicing pending' }
        else { Check 'cleanup' { RunNative dism.exe @('/Online','/Cleanup-Image','/StartComponentCleanup','/NoRestart') } }
    }
    $afterCleanup = Used
    Check 'componentStore' { RunNative dism.exe @('/Online','/Cleanup-Image','/ScanHealth') 'No component store corruption detected' }
    Check 'protectedFiles' { RunNative sfc.exe @('/verifyonly') 'Windows Resource Protection did not find any integrity violations' }
    Check 'capabilities' {
        foreach ($cap in @('Microsoft.Windows.MSPaint~~~~0.0.1.0','Microsoft.Windows.SnippingTool~~~~0.0.1.0','Microsoft.Windows.PowerShell.ISE~~~~0.0.1.0','App.StepsRecorder~~~~0.0.1.0')) {
            $item = Get-WindowsCapability -Online -Name $cap
            if ($null -eq $item -or $item.State -ne 'NotPresent') { throw "Capability not absent: $cap" }
        }
    }
    Check 'memoryProfile' {
        if ((Get-CimInstance Win32_ComputerSystem).AutomaticManagedPagefile -or @(Get-CimInstance Win32_PageFileUsage).Count -or @(Get-CimInstance Win32_PageFileSetting).Count) { throw 'Paging configured or active' }
        foreach ($f in @('pagefile.sys','swapfile.sys','hiberfil.sys')) { if (Test-Path -LiteralPath "$env:SystemDrive\$f") { throw "Unexpected file: $f" } }
    }
    Check 'serviceProfile' {
        foreach ($n in @('WSearch','Spooler','DiagTrack','CDPSvc','wuauserv')) {
            $svc=Get-Service -Name $n
            if ($svc.Status -ne 'Stopped' -or $svc.StartType -ne 'Disabled') { throw "Unexpected service state: $n" }
        }
        if ((Get-Service sshd).Status -ne 'Running') { throw 'sshd not running' }
    }
    Check 'recovery' {
        RunNative reagentc.exe @('/info') 'Windows RE status:\s*Disabled'
        foreach ($f in @("$env:WINDIR\System32\Recovery\Winre.wim","$env:SystemDrive\Recovery\WindowsRE\Winre.wim")) { if (Test-Path -LiteralPath $f) { throw "Recovery WIM remains: $f" } }
    }
    Check 'browserRegistration' {
        $r = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue)
        if (@($r | Where-Object DisplayName -eq 'Microsoft Edge').Count) { throw 'Standalone browser registered' }
        if (-not @($r | Where-Object DisplayName -eq 'Microsoft Edge WebView2 Runtime').Count) { throw 'WebView2 registration missing' }
        $edge = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application'
        if ((Test-Path $edge) -and @(Get-ChildItem $edge -Filter msedge.exe -Recurse -File).Count) { throw 'Browser executable remains' }
        $web = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView\Application'
        if (-not (Test-Path $web) -or -not @(Get-ChildItem $web -Filter msedgewebview2.exe -Recurse -File).Count) { throw 'WebView2 executable missing' }
    }
    Check 'execution' {
        $compat = Join-Path $RuntimeDir 'compat\test.ps1'
        RunNative powershell.exe @('-NoProfile','-ExecutionPolicy','Bypass','-File',$compat)
    }
    Check 'noPendingAfter' {
        if ((Test-Path "$env:WINDIR\WinSxS\pending.xml") -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')) { throw 'Reboot required; rerun acceptance after reboot' }
    }
    $after = Used
} finally {
    $result = [ordered]@{timestamp=(Get-Date -Format o); checks=$checks; cleanupRequested=[bool]$Cleanup; beforeBytes=$before; afterCleanupBytes=$afterCleanup; afterValidationBytes=$after; webViewFunctionalTest='not performed'; arm64ecTest='not performed'; passed=($null -ne $after -and @($checks.Values | Where-Object { $_ -ne 'passed' }).Count -eq 0)}
    $json = $result | ConvertTo-Json -Depth 5
    $json | Set-Content -LiteralPath $reportPath -Encoding UTF8
    Write-Host $json
    Stop-Transcript
}
if (-not $result.passed) { exit 1 }
exit 0
