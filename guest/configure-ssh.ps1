# Run as administrator on the deployed Windows guest, after OOBE.
# Supply an OpenSSH public key file. No embedded password or private key.
param([Parameter(Mandatory=$true)][string]$PublicKeyFile)
$ErrorActionPreference = 'Stop'
$log = Join-Path $env:ProgramData 'WinArm\ssh-config.log'
New-Item (Split-Path $log) -ItemType Directory -Force | Out-Null
Start-Transcript -Path $log -Append
try {
  $key = (Get-Content -LiteralPath $PublicKeyFile -Raw).Trim()
  if ($key -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/=]+(?: [^\r\n]*)?$') { throw 'Expected one OpenSSH public key' }
  $dir = Join-Path $env:ProgramData 'ssh'; New-Item $dir -ItemType Directory -Force | Out-Null
  $file = Join-Path $dir 'administrators_authorized_keys'
  Set-Content -LiteralPath $file -Value $key -Encoding ascii
  & icacls.exe $file /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
  if ($LASTEXITCODE) { throw 'Authorized keys ACL failed' }
  Set-Service sshd -StartupType Automatic
  Start-Service sshd
  $config = Join-Path $dir 'sshd_config'
  $text = Get-Content -LiteralPath $config -Raw
  # Put global directives before any Match block. First obtained value wins.
  $text = "PasswordAuthentication no`r`nPubkeyAuthentication yes`r`n" + $text
  Set-Content -LiteralPath $config -Value $text -Encoding ascii
  & "$env:WINDIR\System32\OpenSSH\sshd.exe" -t
  if ($LASTEXITCODE) { throw 'sshd_config validation failed' }
  if (-not (Get-NetFirewallRule -Name WinArm-SSH -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name WinArm-SSH -DisplayName 'WinArm SSH' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow | Out-Null
  }
  New-Item HKLM:\SOFTWARE\OpenSSH -Force | Out-Null
  New-ItemProperty HKLM:\SOFTWARE\OpenSSH -Name DefaultShell -Value "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -PropertyType String -Force | Out-Null
  Restart-Service sshd
  Get-Service sshd
} finally { Stop-Transcript }
