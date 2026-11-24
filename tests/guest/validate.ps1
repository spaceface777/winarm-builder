# Run elevated. -ScanUpdates ONLY on intact reference, not on pruned derivative.
param([switch]$ScanUpdates,[string]$FixturesDir)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:ProgramData 'WinArm\validation'
New-Item $dir -ItemType Directory -Force | Out-Null
$report = [ordered]@{ timestamp=(Get-Date).ToUniversalTime().ToString('o'); checks=[ordered]@{} }
function Check([string]$Name,[scriptblock]$Action) {
  try { $report.checks[$Name] = @{ok=$true;result=(& $Action | Out-String -Width 240)} }
  catch { $report.checks[$Name] = @{ok=$false;error=$_.Exception.Message} }
}
Start-Transcript -Path (Join-Path $dir 'transcript.txt') -Append
try {
  Check 'OS' { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select-Object ProductName,EditionID,DisplayVersion,CurrentBuild,UBR; [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture }
  Check 'packages' { Get-WindowsPackage -Online | Select-Object PackageName,PackageState | Format-Table -AutoSize }
  Check 'pending' {
    $p = @(Get-WindowsPackage -Online | Where-Object { $_.PackageState -match 'Pending' })
    if ($p.Count -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path "$env:WINDIR\WinSxS\pending.xml")) { throw 'CBS pending reboot/operations' }
    'No detected pending CBS state'
  }
  Check 'SSH' { Get-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'; Get-Service sshd; Get-NetTCPConnection -LocalPort 22 -State Listen -ErrorAction SilentlyContinue }
  Check 'openssh-binary-versions' {
    $sshd = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
    if (-not (Test-Path $sshd)) { throw 'Missing sshd.exe' }
    Get-ChildItem (Split-Path $sshd) -Filter '*.exe' | ForEach-Object { [pscustomobject]@{ Name=$_.Name; FileVersion=$_.VersionInfo.FileVersion; ProductVersion=$_.VersionInfo.ProductVersion; SHA256=(Get-FileHash $_.FullName -Algorithm SHA256).Hash } } | Format-Table -AutoSize
  }
  Check 'services' { Get-Service wuauserv,UsoSvc,WaaSMedicSvc,WinDefend,WdNisSvc,edgeupdate,edgeupdatem,WSearch,TrustedInstaller -ErrorAction SilentlyContinue | Format-Table Name,Status,StartType }
  Check 'pruning-payload-evidence' {
    foreach ($p in @("$env:ProgramFiles\Windows Defender","${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe","$env:WINDIR\System32\wuaueng.dll","$env:WINDIR\System32\Recovery\Winre.wim")) { [pscustomobject]@{Path=$p;Exists=(Test-Path $p)} }
  }
  Check 'defender-versions' { if (Get-Command Get-MpComputerStatus -ErrorAction SilentlyContinue) { Get-MpComputerStatus | Select-Object AMProductVersion,AMEngineVersion,AntivirusSignatureVersion,AntivirusSignatureLastUpdated } }
  Check 'edge-versions' { Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft\Edge\Application","${env:ProgramFiles(x86)}\Microsoft\EdgeWebView\Application" -ErrorAction SilentlyContinue | Select-Object Name }
  Check 'storage' { Get-Volume -DriveLetter C | Select-Object Size,SizeRemaining; & compact.exe /CompactOS:query }
  Check 'memory' { Get-CimInstance Win32_OperatingSystem | Select-Object TotalVisibleMemorySize,FreePhysicalMemory; Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 20 Name,WorkingSet64 }
  Check 'network' { Get-NetIPConfiguration; Resolve-DnsName www.microsoft.com -ErrorAction Stop }
  Check 'powershell' { $PSVersionTable; & cmd.exe /c ver; if ($LASTEXITCODE) {throw 'cmd failed'} }
  Check 'dotnet' { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' | Select-Object Release,Version }
  Check 'wmi' { Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version }
  Check 'WinRE' { & reagentc.exe /info }
  if ($FixturesDir) {
    foreach ($arch in @('arm64','x86','x64','arm64ec')) {
      $f = Join-Path $FixturesDir "$arch.exe"
      Check "exec-$arch" { if (-not (Test-Path $f)) {throw "Missing fixture $f"}; & $f; if ($LASTEXITCODE -ne 0) {throw "Exit $LASTEXITCODE"} }
    }
  } else { $report.checks['emulation'] = @{ok=$false;error='Not tested: provide ARM64, x86, x64 and ARM64EC fixture binaries'} }
  if ($ScanUpdates) {
    Check 'update-scan' {
      $session = New-Object -ComObject Microsoft.Update.Session
      $searcher = $session.CreateUpdateSearcher()
      $searcher.Online = $true
      $result = $searcher.Search('IsInstalled=0 and IsHidden=0')
      "ResultCode=$($result.ResultCode) Count=$($result.Updates.Count)"
      if ($result.ResultCode -ne 2) { throw "Update scan incomplete: $($result.ResultCode)" }
      foreach ($u in $result.Updates) { "KB=$($u.KBArticleIDs -join ',') Title=$($u.Title)" }
      if ($result.Updates.Count) { "APPLICABLE UPDATES REMAIN: review and install appropriate updates before approval." }
    }
    if ($report.checks['update-scan'].result -match 'APPLICABLE UPDATES REMAIN') { $report.checks['update-scan'].ok = $false }
  }
} finally {
  $report | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $dir 'report.json') -Encoding UTF8
  Stop-Transcript
}
Write-Host "Review $dir\report.json; checks are observations, not a release certificate."
