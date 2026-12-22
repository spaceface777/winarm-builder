@echo off
rem Windows runs this once, as SYSTEM, at the end of the first boot.
msiexec /i "%~dp0openssh.msi" /qn /norestart
icacls "%ProgramData%\ssh\administrators_authorized_keys" /inheritance:r /grant *S-1-5-32-544:F /grant *S-1-5-18:F
netsh advfirewall firewall add rule name="SSH" dir=in action=allow protocol=TCP localport=22
reg add HKLM\SOFTWARE\OpenSSH /v DefaultShell /d "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" /f
for /d %%D in ("%ProgramFiles(x86)%\Microsoft\Edge\Application\*") do if exist "%%D\Installer\setup.exe" "%%D\Installer\setup.exe" --uninstall --msedge --channel=stable --system-level --force-uninstall
del "%~dp0openssh.msi"
