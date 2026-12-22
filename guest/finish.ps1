# Run via elevated SSH or the dev administrator console, after OOBE.
# -MeasureOnly does not request changes. Reboot after first configuration.
param([switch]$MeasureOnly,[switch]$KeepEdge,[switch]$Factory)
$ErrorActionPreference = 'Stop'
$logdir = Join-Path $env:ProgramData 'WinArm\runtime'
New-Item $logdir -ItemType Directory -Force | Out-Null
Start-Transcript -Path (Join-Path $logdir 'finish.log') -Append
$failures = @()
function Step($StepLabel,[scriptblock]$Body,[object[]]$StepArguments=@()) {
    Write-Host "[$(Get-Date -Format o)] $StepLabel"
    try { & $Body @StepArguments }
    catch { $script:failures += "${StepLabel}: $_"; Write-Warning "${StepLabel}: $_" }
}
function Native($Exe,[string[]]$Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe exited $LASTEXITCODE" }
}
function BrowserRegistration {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match '^Microsoft Edge( WebView2 Runtime)?$' }
}
function WebViewPaths {
    $root = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView\Application'
    if (Test-Path -LiteralPath $root) {
        Get-ChildItem -LiteralPath $root -Filter msedgewebview2.exe -Recurse -File | Select-Object -ExpandProperty FullName
    }
}
function RemoveBrowser {
    $registrations = @(BrowserRegistration)
    $web = @($registrations | Where-Object DisplayName -eq 'Microsoft Edge WebView2 Runtime')
    $webFiles = @(WebViewPaths)
    if ($web.Count -eq 0 -or $webFiles.Count -eq 0) { throw 'Cannot establish WebView2 registration and executable; browser retained' }
    $edge = @($registrations | Where-Object DisplayName -eq 'Microsoft Edge')
    $edgeRoot = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application'
    if ($edge.Count -gt 1) { throw 'Ambiguous Edge uninstall registration' }
    if ($edge.Count -eq 1) {
        $version = [string]$edge[0].DisplayVersion
        if ($version -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'Unexpected browser version' }
        $exe = Join-Path $edgeRoot "$version\Installer\setup.exe"
        # Only the exact browser uninstall command is allowed. Never uninstall EdgeCore or WebView2.
        $match = [regex]::Match([string]$edge[0].UninstallString, '^"([^"]+)"\s+(.+)$')
        if (-not $match.Success -or $match.Groups[1].Value -ne $exe) { throw 'Unexpected browser installer path' }
        $uninstallArgs = @($match.Groups[2].Value.Trim() -split '\s+')
        $allowed = @('--uninstall','--msedge','--channel=stable','--system-level','--verbose-logging')
        if (@($uninstallArgs | Where-Object { $_ -cnotin $allowed }).Count -or '--uninstall' -cnotin $uninstallArgs -or '--msedge' -cnotin $uninstallArgs -or '--system-level' -cnotin $uninstallArgs) { throw 'Unexpected browser uninstall arguments' }
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Registered browser installer missing' }
        $proc = Start-Process -FilePath $exe -ArgumentList $uninstallArgs -Wait -PassThru
        Write-Host "Edge uninstall exit code: $($proc.ExitCode)"
        if ($proc.ExitCode -notin @(0,19)) { throw "Browser uninstall exited $($proc.ExitCode)" }
    }
    if (@(BrowserRegistration | Where-Object DisplayName -eq 'Microsoft Edge').Count) { throw 'Browser remains registered' }
    if ((Test-Path -LiteralPath $edgeRoot) -and @(Get-ChildItem -LiteralPath $edgeRoot -Filter msedge.exe -Recurse -File).Count) { throw 'Standalone browser executable remains' }
    if (@(BrowserRegistration | Where-Object DisplayName -eq 'Microsoft Edge WebView2 Runtime').Count -eq 0 -or @(WebViewPaths).Count -eq 0) { throw 'WebView2 registration or executable lost' }
    Write-Host 'Browser absent; WebView2 registration and executable present (functional test not performed)'
}
try {
    $setup = Get-ItemProperty 'HKLM:\SYSTEM\Setup'
    if ($Factory -and (([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -notmatch '-500$') -or -not (Test-Path C:\factory\WINARM-FACTORY.ID) -or (Test-Path C:\Users\dev))) { throw 'Factory mode requires the dedicated audit reference' }
    if (-not $Factory -and -not $MeasureOnly -and ($setup.OOBEInProgress -or $setup.SystemSetupInProgress)) { throw 'Setup/OOBE is still in progress; no finalization changes made.' }
    if (-not $MeasureOnly) {
        Step 'No pagefile' {
            $cs = Get-CimInstance Win32_ComputerSystem
            if ($cs.AutomaticManagedPagefile) { Set-CimInstance -InputObject $cs -Property @{AutomaticManagedPagefile=$false} | Out-Null }
            Get-CimInstance Win32_PageFileSetting | Remove-CimInstance
            $reg = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management',$true)
            $reg.SetValue('PagingFiles',[string[]]@(),[Microsoft.Win32.RegistryValueKind]::MultiString); $reg.Close()
            Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' CrashDumpEnabled 0
        }
        Step 'Delete inactive stale pagefile' {
            $cs = Get-CimInstance Win32_ComputerSystem
            $active = @(Get-CimInstance Win32_PageFileUsage -ErrorAction Stop)
            $file = "$env:SystemDrive\pagefile.sys"
            if ($cs.AutomaticManagedPagefile -or $active.Count) { Write-Host 'Pagefile still active or automatically managed; reboot and rerun finish (no deletion attempted)' }
            elseif (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force -ErrorAction Stop }
        }
        Step 'No hibernation' { Native powercfg.exe @('/h','off') }
        Step 'Remove WinRE' {
            # Supported online deregistration first; only then delete exact recovery WIM paths.
            $info = & reagentc.exe /info 2>&1
            $rc = $LASTEXITCODE; $info | Out-Host
            if ($rc -ne 0) { throw "reagentc /info exited $rc; payload retained" }
            if (($info -join "`n") -notmatch 'Windows RE status:\s*Disabled') {
                if (($info -join "`n") -notmatch 'Windows RE status:\s*Enabled') { throw 'Unrecognized WinRE status; payload retained' }
                & reagentc.exe /disable
                $disableRc = $LASTEXITCODE
                if ($disableRc -notin @(0,2)) { throw "reagentc /disable exited $disableRc" }
                $info = & reagentc.exe /info 2>&1
                $rc = $LASTEXITCODE; $info | Out-Host
                if ($rc -ne 0 -or ($info -join "`n") -notmatch 'Windows RE status:\s*Disabled') { throw 'Could not verify WinRE disabled; payload retained' }
            } else { Write-Host 'WinRE already disabled' }
            foreach ($f in @("$env:WINDIR\System32\Recovery\Winre.wim", "$env:SystemDrive\Recovery\WindowsRE\Winre.wim")) {
                if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction Stop }
                if (Test-Path -LiteralPath $f) { throw "WinRE file remains: $f" }
            }
        }
        foreach ($name in @('WSearch','Spooler','DiagTrack','CDPSvc','wuauserv')) {
            Step "Disable service $name" {
                param([string]$ServiceName)
                $svc = Get-Service -Name $ServiceName -ErrorAction Stop
                if ($svc.StartType -ne 'Disabled') { Set-Service -Name $ServiceName -StartupType Disabled -ErrorAction Stop }
                if ($svc.Status -ne 'Stopped') { Stop-Service -Name $ServiceName -ErrorAction Stop }
                $svc = Get-Service -Name $ServiceName -ErrorAction Stop
                if ($svc.Status -ne 'Stopped' -or $svc.StartType -ne 'Disabled') { throw 'Service state verification failed' }
            } @($name)
        }
        if (-not $KeepEdge) { Step 'Remove standalone Edge' { RemoveBrowser } }
    }
    $cs = Get-CimInstance Win32_ComputerSystem; $os = Get-CimInstance Win32_OperatingSystem
    $vol = Get-Volume -DriveLetter ($env:SystemDrive.TrimEnd(':'))
    $setup = Get-ItemProperty 'HKLM:\SYSTEM\Setup'
    $mem = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory
    $report = [ordered]@{
        timestamp=(Get-Date -Format o); measureOnly=[bool]$MeasureOnly; failures=$failures
        oobeInProgress=$setup.OOBEInProgress; systemSetupInProgress=$setup.SystemSetupInProgress
        build=$os.BuildNumber; architecture=$env:PROCESSOR_ARCHITECTURE; user=[Environment]::UserName
        automaticManagedPagefile=$cs.AutomaticManagedPagefile
        pagingFiles=@((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management').PagingFiles)
        activePagefiles=@(Get-CimInstance Win32_PageFileUsage | Select-Object Name,AllocatedBaseSize,CurrentUsage,PeakUsage)
        hiberfile=(Test-Path -LiteralPath "$env:SystemDrive\hiberfil.sys")
        pagefile=(Test-Path -LiteralPath "$env:SystemDrive\pagefile.sys")
        swapfile=(Test-Path -LiteralPath "$env:SystemDrive\swapfile.sys")
        winreSystem=(Test-Path -LiteralPath "$env:WINDIR\System32\Recovery\Winre.wim")
        winreRecovery=(Test-Path -LiteralPath "$env:SystemDrive\Recovery\WindowsRE\Winre.wim")
        diskSizeBytes=$vol.Size; diskFreeBytes=$vol.SizeRemaining; diskUsedBytes=($vol.Size-$vol.SizeRemaining)
        totalRAMKiB=$os.TotalVisibleMemorySize; freeRAMKiB=$os.FreePhysicalMemory
        availableMiB=$mem.AvailableMBytes; committedBytes=$mem.CommittedBytes; commitLimitBytes=$mem.CommitLimit
        pagefileLengthBytes=$(if (Test-Path -LiteralPath "$env:SystemDrive\pagefile.sys") { (Get-Item -LiteralPath "$env:SystemDrive\pagefile.sys" -Force).Length } else { 0 })
        webViewExecutables=@(WebViewPaths)
        sshd=(Get-Service sshd).Status.ToString()
        sshVersion=(Get-Item "$env:WINDIR\System32\OpenSSH\sshd.exe").VersionInfo.FileVersion
        services=@(Get-Service -Name WinDefend,WdNisSvc,Sense,wuauserv,UsoSvc,WaaSMedicSvc,DoSvc,edgeupdate,edgeupdatem,WSearch,Spooler,DiagTrack,CDPSvc -ErrorAction SilentlyContinue | Select-Object Name,Status,StartType | ForEach-Object { [ordered]@{name=$_.Name;status=$_.Status.ToString();startType=$_.StartType.ToString()} })
        browserRegistration=@(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'Microsoft Edge' } | Select-Object DisplayName,DisplayVersion,UninstallString,InstallLocation)
        processes=@(Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 20 Name,Id,WorkingSet64,PrivateMemorySize64)
    }
    $json = $report | ConvertTo-Json -Depth 6
    $json | Set-Content -Path (Join-Path $logdir 'runtime.json') -Encoding UTF8
    $json
    if ($failures.Count) { exit 1 }
} finally { Stop-Transcript }
