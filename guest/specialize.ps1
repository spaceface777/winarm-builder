$ErrorActionPreference = 'Stop'
$ErrorCount = 0
function Step($Name, [scriptblock]$Body) {
    Write-Output "[$(Get-Date -Format o)] $Name"
    try { & $Body; Write-Output "OK $Name" }
    catch { $script:ErrorCount++; Write-Output "FAIL ${Name}: $_" }
}
function Native($Exe, [string[]]$Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe exited $LASTEXITCODE" }
}
Step 'Disable paging and crash dumps' {
    $reg = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management',$true)
    $reg.SetValue('PagingFiles', [string[]]@(), [Microsoft.Win32.RegistryValueKind]::MultiString)
    $reg.Close()
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' CrashDumpEnabled 0
}
Step 'Disable hibernation and fast startup' {
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' HibernateEnabled 0
    New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -Value 0 -PropertyType DWord -Force | Out-Null
    Native powercfg.exe @('/h','off')
}
Step 'Configure SSH' {
    $dir = Join-Path $env:ProgramData 'ssh'
    $bin = Join-Path $env:WINDIR 'System32\OpenSSH'
    New-Item $dir -ItemType Directory -Force | Out-Null
    $key = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'authorized.pub') -Raw).Trim()
    if ($key -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/=]+(?: [^\r\n]*)?$') { throw 'Invalid public key' }
    $file = Join-Path $dir 'administrators_authorized_keys'
    # Strip key comment, which may be Unicode. Never log key content.
    $parts = $key.Split(' '); Set-Content -LiteralPath $file -Value ($parts[0]+' '+$parts[1]) -Encoding ascii
    Native icacls.exe @($file,'/inheritance:r','/grant:r','*S-1-5-32-544:F','*S-1-5-18:F')
    $config = Join-Path $dir 'sshd_config'
    if (Get-Service sshd | Where-Object Status -eq 'Running') { Stop-Service sshd -ErrorAction Stop }
    if (Get-ChildItem $dir -Filter 'ssh_host_*_key' -ErrorAction Stop) { throw 'Unexpected existing host key; expected a never-booted template' }
    @('PubkeyAuthentication yes','PasswordAuthentication no','AuthenticationMethods publickey','AllowUsers dev','Subsystem sftp sftp-server.exe','Match Group administrators','    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys') | Set-Content -LiteralPath $config -Encoding ascii
    Native (Join-Path $bin 'ssh-keygen.exe') @('-A')
    Native (Join-Path $bin 'sshd.exe') @('-t')
    New-Item HKLM:\SOFTWARE\OpenSSH -Force | Out-Null
    New-ItemProperty HKLM:\SOFTWARE\OpenSSH -Name DefaultShell -Value "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -PropertyType String -Force | Out-Null
    if (-not (Get-NetFirewallRule -Name WinArm-SSH -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name WinArm-SSH -DisplayName 'WinArm SSH' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow | Out-Null
    }
    Set-Service sshd -StartupType Automatic
    Start-Service sshd
    Get-Service sshd | Format-List Name,Status,StartType
    Get-ChildItem $dir -Filter 'ssh_host_*.pub' | ForEach-Object { Native (Join-Path $bin 'ssh-keygen.exe') @('-lf',$_.FullName) }
}
exit $ErrorCount
