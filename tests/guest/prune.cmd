@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Invoked only by run.cmd with OFF/WORK/JOB/DOP defined. No online DISM commands.
if not defined OFF exit /b 2
if /i not "%OFF%"=="%WORK%\offline" exit /b 2
if not exist "%OFF%\Windows\System32\config\SYSTEM" exit /b 2
if not exist "%WORK%\WINARM-WORK.ID" exit /b 2
rem Exact package identities must be reviewed against the inventory before adding.
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\remove-appx.txt") do (
  call :dism /Remove-ProvisionedAppxPackage /PackageName:"%%P" || exit /b 1
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\remove-capabilities.txt") do (
  call :cap "%%P" || exit /b 1
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\remove-features.txt") do (
  call :feature "%%P" || exit /b 1
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\remove-iot.txt") do (
  call :dism /Disable-Feature /FeatureName:"%%P" /PackageName:@Package || exit /b 1
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\remove-packages.txt") do (
  call :dism /Remove-Package /PackageName:"%%P" || exit /b 1
)
rem ResetBase is confined to the disposable derivative. Failure stops before raw modifications.
call :dism /Cleanup-Image /StartComponentCleanup /ResetBase || exit /b 1
rem WinRE is not used; no recovery partition is deployed. Remove only its WIM.
if exist "%OFF%\Windows\System32\Recovery\Winre.wim" (
  attrib -r -s -h "%OFF%\Windows\System32\Recovery\Winre.wim"
  del /f /q "%OFF%\Windows\System32\Recovery\Winre.wim"
  if exist "%OFF%\Windows\System32\Recovery\Winre.wim" exit /b 1
)
rem Services are changed in the offline SYSTEM hive only. Keep CBS, AppX, WOF, RPC, etc.
reg load HKLM\WINARM_OFFSYSTEM "%OFF%\Windows\System32\config\SYSTEM" || exit /b 1
set "BAD=0"
for /f "tokens=*" %%K in ('reg query HKLM\WINARM_OFFSYSTEM ^| findstr /r /i "ControlSet[0-9][0-9][0-9]$"') do (
  for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\disable-services.txt") do call :svc "%%K" "%%P" 4
  call :svc "%%K" sshd 2
)
reg unload HKLM\WINARM_OFFSYSTEM || exit /b 1
if not "%BAD%"=="0" exit /b 1
rem This baseline does NOT certify complete Defender/Edge/WU payload removal.
rem No wildcard deletion in WinSxS, no ownership changes to the component store.
exit /b 0
:dism
echo DISM %*
dism %DOP% /Image:"%OFF%" %*
set "RC=%errorlevel%"
if "%RC%"=="3010" (echo WARNING: pending reboot after %* & exit /b 0)
exit /b %RC%
:cap
rem Skip only when the exact known name is absent in successful inventory.
findstr /i /l /c:"%~1" "%JOB%\before-Capabilities.txt" >nul || (echo Capability absent: %~1 & exit /b 0)
call :dism /Remove-Capability /CapabilityName:"%~1"
exit /b %errorlevel%
:feature
findstr /i /l /c:"%~1 " "%JOB%\before-Features.txt" >nul || (echo Feature absent: %~1 & exit /b 0)
call :dism /Disable-Feature /FeatureName:"%~1" /Remove
exit /b %errorlevel%
:svc
reg query "%~1\Services\%~2" >nul 2>&1 || (echo Service absent: %~2 & exit /b 0)
reg add "%~1\Services\%~2" /v Start /t REG_DWORD /d %~3 /f || set "BAD=1"
exit /b 0
