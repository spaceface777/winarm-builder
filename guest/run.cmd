@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "WORK=%~d0"
if not exist "%WORK%\WINARM-WORK.ID" exit /b 2
set "WORKID="
set /p "WORKID="<"%WORK%\WINARM-WORK.ID"
if not "%WORKID%"=="WINARM-WORK-V1" (echo Invalid WORK marker. & exit /b 2)
if not exist "%WORK%\request.cmd" (echo No job queued. & exit /b 2)
call "%WORK%\request.cmd"
if not defined JOBID exit /b 2
set "JOB=%WORK%\jobs\%JOBID%"
if not exist "%JOB%\request.json" exit /b 2
if exist "%JOB%\status.txt" (echo Job already started; queue a fresh job. & exit /b 2)
set "OFF=%WORK%\offline"
set "ART=%WORK%\artifacts"
set "WIMLIB=%WORK%\tools\wimlib\wimlib-imagex.exe"
set "DOP=/English /ScratchDir:%WORK%\scratch /LogPath:%JOB%\dism.log"
set "TEMP=%WORK%\scratch"
set "TMP=%TEMP%"
if not exist "%TEMP%" mkdir "%TEMP%"
>"%JOB%\status.txt" echo running
>"%JOB%\console.log" echo Start %date% %time% %STAGE% %JOBID%
echo Job: %JOBID%  Stage: %STAGE%  Logs: %JOB%
rem The original Setup PE has no findstr on PATH. Test the staged native binary first.
set "PATH=%WORK%\tools\pe;%PATH%"
if not exist "%WORK%\tools\pe\findstr.exe" (echo Missing staged findstr.exe & goto failed)
call :exec "%WORK%\tools\pe\findstr.exe" /x /c:"WINARM-WORK-V1" "%WORK%\WINARM-WORK.ID" || goto failed
rem Confirm the same name resolution used by the later scripts.
call :exec findstr /x /c:"WINARM-WORK-V1" "%WORK%\WINARM-WORK.ID" || goto failed
if /i "%STAGE%"=="probe" goto probe
if /i "%STAGE%"=="service" goto service
if /i "%STAGE%"=="prune" goto prune
if /i "%STAGE%"=="deploy" goto deploy
if /i "%STAGE%"=="reference" goto reference
if /i "%STAGE%"=="recapture" goto recapture
if /i "%STAGE%"=="reference-report" goto referencereport
goto failed
:probe
call :exec ver || goto failed
call :exec set PROCESSOR_ARCHITECTURE || goto failed
call :exec dism %DOP% /Get-WimInfo /WimFile:"%WORK%\inputs\original.wim" /Index:1 || goto failed
call :exec "%WIMLIB%" --version || goto failed
call :exec "%WIMLIB%" info "%WORK%\inputs\original.wim" || goto failed
call :disks || goto failed
goto success
:service
if /i "%BASE%"=="original.wim" (set "SOURCE=%WORK%\inputs\original.wim") else (set "SOURCE=%ART%\vanilla-updated.wim")
if not exist "%SOURCE%" goto failed
if exist "%ART%\vanilla-candidate.wim" (echo Existing candidate. Archive manually. & goto failed)
if "%RESUME_SSH%"=="1" goto resumessh
call :fresh || goto failed
call :exec dism %DOP% /Apply-Image /ImageFile:"%SOURCE%" /Index:1 /ApplyDir:"%OFF%" /CheckIntegrity || goto failed
call :inventory before || goto failed
call :sshstate before-ssh || goto failed
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\before-ssh.txt" >nul
if errorlevel 1 (
  call :installssh || goto failed
)
goto preupdates
:resumessh
if /i not "%BASE%"=="original.wim" (echo Resume requires original.wim & goto failed)
if not exist "%OFF%\Windows\System32\config\SYSTEM" goto failed
if exist "%WORK%\offline-source.txt" goto failed
if exist "%ART%\vanilla-candidate.wim.partial.wim" goto failed
call :inventory before || goto failed
findstr /i /r /c:"EditionID *REG_SZ *IoTEnterpriseS *$" "%JOB%\before-version.txt" >nul || (echo Resume edition check failed & goto failed)
findstr /i /r /c:"UBR *REG_DWORD *0x6ce *$" "%JOB%\before-version.txt" >nul || (echo Resume UBR check failed & goto failed)
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\before-packages.txt" >nul && (echo Resume blocked by pending packages & goto failed)
if exist "%OFF%\Windows\WinSxS\pending.xml" (echo Resume blocked by pending.xml & goto failed)
:preupdates
call :sshstate pre-lcu-ssh || goto failed
if "%RESUME_SSH%"=="1" (
  findstr /i /c:"Image Version: 10.0.26100.1742" "%JOB%\pre-lcu-ssh.txt" >nul || (echo Resume build check failed & goto failed)
)
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\pre-lcu-ssh.txt" >nul || (echo OpenSSH capability not installed. Stop before LCU. & goto failed)
>"%JOB%\checkpoint.txt" echo pre-lcu-ssh-verified
if /i "%BASE%"=="original.wim" if defined PREREQ (
  call :exec dism %DOP% /Image:"%OFF%" /Add-Package /PackagePath:"%WORK%\inputs\prereq\%PREREQ%" || goto failed
)
>>"%JOB%\checkpoint.txt" echo prerequisite-pass-complete
if not exist "%WORK%\inputs\os\%LCU%" goto failed
call :exec dism %DOP% /Image:"%OFF%" /Add-Package /PackagePath:"%WORK%\inputs\os\%LCU%" || goto failed
>>"%JOB%\checkpoint.txt" echo lcu-complete
for %%F in ("%WORK%\inputs\dotnet\*.msu") do if exist "%%~fF" (call :exec dism %DOP% /Image:"%OFF%" /Add-Package /PackagePath:"%%~fF" || goto failed)
>>"%JOB%\checkpoint.txt" echo dotnet-complete
call :inventory after || goto failed
call :sshstate post-lcu-ssh || goto failed
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\post-lcu-ssh.txt" >nul || (echo OpenSSH capability not installed after LCU. & goto failed)
call :capture "%OFF%" "%ART%\vanilla-candidate.wim" || goto failed
>>"%JOB%\checkpoint.txt" echo candidate-captured
>"%WORK%\offline-source.txt" echo candidate
>"%JOB%\next.txt" echo Candidate only. Check pending states, online scan and recovery/independent products before promotion.
goto success
:prune
if not exist "%ART%\vanilla-updated.wim" goto failed
if exist "%ART%\pruned.wim" (echo Existing pruned WIM. Archive manually. & goto failed)
if exist "%WORK%\offline-source.txt" if exist "%OFF%\Windows\System32\config\SYSTEM" (
  findstr /x /c:"master" "%WORK%\offline-source.txt" >nul && goto reusemaster
)
call :fresh || goto failed
call :exec dism %DOP% /Apply-Image /ImageFile:"%ART%\vanilla-updated.wim" /Index:1 /ApplyDir:"%OFF%" /CheckIntegrity || goto failed
:reusemaster
rem Consume the reuse marker before any modification (including inventory/health).
if exist "%WORK%\offline-source.txt" del /f "%WORK%\offline-source.txt"
call :inventory before || goto failed
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\before-packages.txt" >nul && (echo Pending CBS operations. Finalize reference before pruning. & goto failed)
if exist "%OFF%\Windows\WinSxS\pending.xml" (echo pending.xml present; do not prune. & goto failed)
call :exec call "%WORK%\guest\prune.cmd" || goto failed
call :inventory after || goto failed
call :capture "%OFF%" "%ART%\pruned.wim" || goto failed
>"%JOB%\next.txt" echo Baseline derivative, NOT certified fully stripped. Review payload and emulation tests before release.
goto success
:reference
set "SOURCE=%ART%\vanilla-candidate.wim"
goto deploycommon
:deploy
set "SOURCE=%ART%\pruned.wim"
:deploycommon
if not exist "%SOURCE%" goto failed
call :disks || goto failed
echo Partition the NEW target disk manually according to README. No clean command.
echo Assign S: to EFI, W: to Windows; verify neither belongs to WORK.
echo If not yet done, type diskpart in another console or enter a temporary shell now.
cmd /k "echo Type EXIT to return to deployment after partitioning."
if /i "%WORK%"=="W:" goto failed
if /i "%WORK%"=="S:" goto failed
if exist W:\WINARM-WORK.ID goto failed
if exist S:\WINARM-WORK.ID goto failed
if not exist W:\nul goto failed
if not exist S:\nul goto failed
if exist W:\Windows goto failed
if exist S:\EFI goto failed
call :disks || goto failed
vol W: | findstr /i /c:"WINARM_TARGET" >nul || goto failed
vol S: | findstr /i /c:"WINARM_EFI" >nul || goto failed
set "CONFIRM="
set /p "CONFIRM=Type APPLY to confirm S: and W: are on the new target disk: "
if not "%CONFIRM%"=="APPLY" goto failed
if /i "%STAGE%"=="reference" (
  call :exec dism %DOP% /Apply-Image /ImageFile:"%SOURCE%" /Index:1 /ApplyDir:W:\ /CheckIntegrity || goto failed
) else (
  call :exec "%WIMLIB%" apply "%SOURCE%" 1 W:\ --compact=lzx --check || goto failed
)
if exist "%WORK%\inputs\drivers\*.inf" goto inject
for /r "%WORK%\inputs\drivers" %%F in (*.inf) do if exist "%%~fF" goto inject
goto provision
:inject
call :exec dism %DOP% /Image:W:\ /Add-Driver /Driver:"%WORK%\inputs\drivers" /Recurse || goto failed
:provision
mkdir W:\Windows\Setup\Scripts 2>nul
copy /y "%WORK%\guest\validate.ps1" W:\Windows\Setup\Scripts\winarm-validate.ps1 >>"%JOB%\console.log" || goto failed
if /i "%STAGE%"=="deploy" (
  copy /y "%WORK%\guest\configure-ssh.ps1" W:\Windows\Setup\Scripts\winarm-configure-ssh.ps1 >>"%JOB%\console.log" || goto failed
  if exist "%WORK%\config\ssh-public-key.pub" copy /y "%WORK%\config\ssh-public-key.pub" W:\Windows\Setup\Scripts\winarm-ssh.pub >>"%JOB%\console.log"
)
call :exec bcdboot W:\Windows /s S: /f UEFI /v || goto failed
if not exist S:\EFI\Boot mkdir S:\EFI\Boot
if not exist S:\EFI\Boot\bootaa64.efi copy /y S:\EFI\Microsoft\Boot\bootmgfw.efi S:\EFI\Boot\bootaa64.efi >>"%JOB%\console.log"
if not exist S:\EFI\Boot\bootaa64.efi goto failed
call :exec bcdedit /store S:\EFI\Microsoft\Boot\BCD /enum all || goto failed
goto success
:referencereport
call :refvolume || goto failed
call :refreport || goto failed
goto success
:recapture
if exist "%ART%\vanilla-candidate.wim" (echo Archive old candidate first. & goto failed)
call :refvolume || goto failed
set "CONFIRM="
set /p "CONFIRM=Type CAPTURE to confirm reference disk is generalized and shut down: "
if not "%CONFIRM%"=="CAPTURE" goto failed
call :exec dism %DOP% /Image:W:\ /Get-Packages /Format:Table || goto failed
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\last.txt" >nul && goto failed
if exist W:\Windows\WinSxS\pending.xml goto failed
call :refreport || goto failed
rem Remove builder-only validation artifacts from the reference before recapture.
if exist W:\ProgramData\WinArm\validation rd /s /q W:\ProgramData\WinArm\validation
if exist W:\Windows\Setup\Scripts\winarm-validate.ps1 del /f W:\Windows\Setup\Scripts\winarm-validate.ps1
if exist "%WORK%\offline-source.txt" del /f "%WORK%\offline-source.txt"
call :capture W:\. "%ART%\vanilla-candidate.wim" || goto failed
goto success
:success
>"%JOB%\status.txt" echo success
>>"%JOB%\console.log" echo Completed %date% %time%
echo SUCCESS. Review logs.
exit /b 0
:failed
>"%JOB%\status.txt" echo failed
>>"%JOB%\console.log" echo FAILED %date% %time%
echo FAILED. Logs: %JOB%\console.log and last.txt. Shut down and collect.
exit /b 1
:exec
>>"%JOB%\console.log" echo [%date% %time%] %*
echo [%time%] %*
%* >"%JOB%\last.txt" 2>&1
set "RC=%errorlevel%"
type "%JOB%\last.txt" >>"%JOB%\console.log"
type "%JOB%\last.txt"
>>"%JOB%\console.log" echo RC=%RC%
if "%RC%"=="3010" (>>"%JOB%\reboot-required.txt" echo %* & exit /b 0)
exit /b %RC%
:sshstate
call :exec dism %DOP% /Image:"%OFF%" /Get-CapabilityInfo /CapabilityName:OpenSSH.Server~~~~0.0.1.0 || exit /b 1
copy /y "%JOB%\last.txt" "%JOB%\%~1.txt" >nul || exit /b 1
if exist "%OFF%\Windows\System32\OpenSSH\sshd.exe" dir "%OFF%\Windows\System32\OpenSSH\*.exe" >"%JOB%\%~1-files.txt" 2>&1
exit /b 0
:installssh
set "SSHDIR=%WORK%\inputs\openssh"
for %%F in (OpenSSH-Server-Package.cab OpenSSH-Server-Package-arm64.cab OpenSSH-Server-Package-arm64_e5f44f05.cab) do if not exist "%SSHDIR%\%%F" exit /b 1
rem Inventory all three downloads, without treating metadata/delta CABs as independent CBS packages.
if exist "%SystemRoot%\System32\expand.exe" for %%F in (OpenSSH-Server-Package.cab OpenSSH-Server-Package-arm64.cab OpenSSH-Server-Package-arm64_e5f44f05.cab) do (
  call :exec expand.exe -D "%SSHDIR%\%%F" || exit /b 1
  copy /y "%JOB%\last.txt" "%JOB%\%%F-list.txt" >nul || exit /b 1
)
rem Use verified canonical FoD source name, not UUP download name.
if not exist "%SSHDIR%\OpenSSH-Server-Package~31bf3856ad364e35~arm64~~.cab" exit /b 1
call :exec dism %DOP% /Image:"%OFF%" /Add-Capability /CapabilityName:OpenSSH.Server~~~~0.0.1.0 /Source:"%SSHDIR%" /LimitAccess || exit /b 1
exit /b 0
:refvolume
call :disks || exit /b 1
echo Assign W: to the reference Windows partition, not WORK.
cmd /k "echo Type EXIT when W: is assigned."
if /i "%WORK%"=="W:" exit /b 1
if exist W:\WINARM-WORK.ID exit /b 1
if not exist W:\Windows\System32\config\SYSTEM exit /b 1
vol W: | findstr /i /c:"WINARM_TARGET" >nul || exit /b 1
exit /b 0
:refreport
if not exist W:\ProgramData\WinArm\validation\report.json (echo Run online validation first. & exit /b 1)
mkdir "%JOB%\online" 2>nul
copy /y W:\ProgramData\WinArm\validation\* "%JOB%\online\" || exit /b 1
exit /b 0
:fresh
rem Rename old tree, never recursively erase it automatically. Clean old trees from WinPE when safe.
if exist "%WORK%\offline-source.txt" del /f "%WORK%\offline-source.txt"
if exist "%OFF%\nul" ren "%OFF%" "offline-old-%JOBID%" || exit /b 1
mkdir "%OFF%" || exit /b 1
exit /b 0
:inventory
for %%I in (Packages Capabilities Features) do (
  call :exec dism %DOP% /Image:"%OFF%" /Get-%%I /Format:Table || exit /b 1
  copy /y "%JOB%\last.txt" "%JOB%\%~1-%%I.txt" >nul
)
call :exec dism %DOP% /Image:"%OFF%" /Get-ProvisionedAppxPackages || exit /b 1
copy /y "%JOB%\last.txt" "%JOB%\%~1-appx.txt" >nul
call :exec dism %DOP% /Image:"%OFF%" /Get-Drivers /All /Format:Table || exit /b 1
copy /y "%JOB%\last.txt" "%JOB%\%~1-drivers.txt" >nul
call :exec dism %DOP% /Image:"%OFF%" /Get-CurrentEdition || exit /b 1
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /CheckHealth || exit /b 1
reg load HKLM\WINARM_OFFSOFTWARE "%OFF%\Windows\System32\config\SOFTWARE" >>"%JOB%\console.log" 2>&1 || exit /b 1
reg query "HKLM\WINARM_OFFSOFTWARE\Microsoft\Windows NT\CurrentVersion" >"%JOB%\%~1-version.txt" 2>&1
reg query "HKLM\WINARM_OFFSOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending" >"%JOB%\%~1-reboot-registry.txt" 2>&1
reg unload HKLM\WINARM_OFFSOFTWARE >>"%JOB%\console.log" 2>&1 || exit /b 1
if exist "%OFF%\Windows\Logs\CBS\CBS.log" copy /y "%OFF%\Windows\Logs\CBS\CBS.log" "%JOB%\%~1-CBS.log" >nul
if exist "%OFF%\Windows\WinSxS\pending.xml" >>"%JOB%\pending.txt" echo %~1 pending.xml present
exit /b 0
:capture
if exist "%~2" exit /b 1
call :exec dism %DOP% /Capture-Image /ImageFile:"%~2.partial.wim" /CaptureDir:"%~1" /Name:"Windows 11 IoT Enterprise LTSC 2024 ARM64" /Compress:fast /CheckIntegrity /Verify || exit /b 1
call :exec "%WIMLIB%" verify "%~2.partial.wim" || exit /b 1
call :exec "%WIMLIB%" info "%~2.partial.wim" || exit /b 1
move "%~2.partial.wim" "%~2" >>"%JOB%\console.log" || exit /b 1
exit /b 0
:disks
>"%JOB%\disks.script" echo list disk
>>"%JOB%\disks.script" echo list volume
call :exec diskpart /s "%JOB%\disks.script"
exit /b %errorlevel%
