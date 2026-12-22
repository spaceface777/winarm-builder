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
if /i "%STAGE%"=="prune-prep" goto pruneprep
if /i "%STAGE%"=="prune-extra" goto pruneextra
if /i "%STAGE%"=="cleanup" goto cleanup
if /i "%STAGE%"=="finalize-offline" goto finalizeoffline
if /i "%STAGE%"=="deploy-next" goto deploynext
if /i "%STAGE%"=="deploy-final" goto deployfinal
if /i "%STAGE%"=="factory-capture" goto factorycapture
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
:pruneprep
call :note "Checking master WIM, promotion evidence, offline hive and source marker"
if not exist "%ART%\vanilla-updated.wim" (call :note "Missing vanilla-updated.wim" & goto failed)
if not exist "%ART%\master.json" (call :note "Missing master.json" & goto failed)
if not exist "%OFF%\Windows\System32\config\SYSTEM" (call :note "Missing offline SYSTEM hive" & goto failed)
if not exist "%WORK%\offline-source.txt" (call :note "Missing offline-source.txt" & goto failed)
set "ORIGIN="
set /p "ORIGIN="<"%WORK%\offline-source.txt"
call :exec type "%WORK%\offline-source.txt" || goto failed
if not "%ORIGIN%"=="master" (call :note "Offline source marker is not master" & goto failed)
call :note "Master marker accepted; starting read-only inventory"
call :inventory before || (call :note "Before inventory failed" & goto failed)
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\before-packages.txt" >nul
if errorlevel 2 (call :note "Package pending-state check could not read inventory" & goto failed)
if not errorlevel 1 (call :note "Pending package state detected" & goto failed)
if exist "%OFF%\Windows\WinSxS\pending.xml" (call :note "pending.xml present" & goto failed)
findstr /i /r /c:"EditionID *REG_SZ *IoTEnterpriseS *$" "%JOB%\before-version.txt" >nul || (call :note "Offline edition check failed" & goto failed)
call :sshstate before-ssh || (call :note "OpenSSH inventory failed" & goto failed)
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\before-ssh.txt" >nul || (call :note "OpenSSH not installed" & goto failed)
call :deepinventory before || (call :note "Deep inventory failed" & goto failed)
call :note "Preflight complete; beginning supported removals"
>"%WORK%\offline-source.txt" echo prune-prep-in-progress
>"%JOB%\checkpoint.txt" echo preflight-complete
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\prep-capabilities.txt") do (
  call :prepcap "%%P" || goto failed
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\prep-features.txt") do (
  call :prepfeature "%%P" || goto failed
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\remove-iot.txt") do (
  call :prepiot "%%P" || goto failed
)
call :inventory after || goto failed
call :deepinventory after || goto failed
call :sshstate after-ssh || goto failed
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\after-ssh.txt" >nul || goto failed
>"%WORK%\offline-source.txt" echo prune-prep-complete
>>"%JOB%\checkpoint.txt" echo supported-removal-pass-complete
>"%JOB%\next.txt" echo Review removal results and pending state. No cleanup, WIM capture, or deploy yet.
goto success
:prepcap
call :exec dism %DOP% /Image:"%OFF%" /Get-CapabilityInfo /CapabilityName:"%~1" || exit /b 1
findstr /i /r /c:"^ *State *: *Not Present *$" "%JOB%\last.txt" >nul && exit /b 0
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\last.txt" >nul || exit /b 1
>>"%JOB%\checkpoint.txt" echo START capability %~1
call :exec dism %DOP% /Image:"%OFF%" /Remove-Capability /CapabilityName:"%~1" || exit /b 1
>>"%JOB%\checkpoint.txt" echo DONE capability %~1
exit /b 0
:prepfeature
call :exec dism %DOP% /Image:"%OFF%" /Get-FeatureInfo /FeatureName:"%~1" || exit /b 1
findstr /i /c:"State : Disabled with Payload Removed" "%JOB%\last.txt" >nul && exit /b 0
>>"%JOB%\checkpoint.txt" echo START feature %~1
call :exec dism %DOP% /Image:"%OFF%" /Disable-Feature /FeatureName:"%~1" /Remove || exit /b 1
>>"%JOB%\checkpoint.txt" echo DONE feature %~1
exit /b 0
:prepiot
call :exec dism %DOP% /Image:"%OFF%" /Get-FeatureInfo /FeatureName:"%~1" /PackageName:@Package || exit /b 1
findstr /i /c:"State : Disabled with Payload Removed" "%JOB%\last.txt" >nul && exit /b 0
>>"%JOB%\checkpoint.txt" echo START iot %~1
call :exec dism %DOP% /Image:"%OFF%" /Disable-Feature /FeatureName:"%~1" /PackageName:@Package || exit /b 1
>>"%JOB%\checkpoint.txt" echo DONE iot %~1
exit /b 0
:deepinventory
dir /b "%OFF%\Windows\servicing\Packages\*.mum" >"%JOB%\%~1-mums.txt" 2>&1 || exit /b 1
dir /b "%OFF%\Windows\WinSxS\Manifests\*.manifest" >"%JOB%\%~1-manifests.txt" 2>&1 || exit /b 1
dir /a "%OFF%\Program Files" >"%JOB%\%~1-program-files.txt" 2>&1
dir /a "%OFF%\Program Files (x86)" >>"%JOB%\%~1-program-files.txt" 2>&1
dir /a "%OFF%\Windows\SystemApps" >"%JOB%\%~1-systemapps.txt" 2>&1
dir /a "%OFF%\Windows\System32\Tasks\Microsoft\Windows" >"%JOB%\%~1-taskdirs.txt" 2>&1
exit /b 0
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
:pruneextra
if not exist "%ART%\vanilla-updated.wim" (call :note "Missing master WIM" & goto failed)
if not exist "%ART%\master.json" (call :note "Missing master evidence" & goto failed)
if not exist "%OFF%\Windows\System32\config\SYSTEM" (call :note "Missing offline SYSTEM hive" & goto failed)
if not exist "%WORK%\offline-source.txt" (call :note "Missing source marker" & goto failed)
set "ORIGIN="
set /p "ORIGIN="<"%WORK%\offline-source.txt"
if "%RESUME_EXTRA%"=="1" (
  if not "%ORIGIN%"=="prune-extra-in-progress" (call :note "Expected in-progress resume marker" & goto failed)
) else (
  if not "%ORIGIN%"=="prune-prep-complete" (call :note "Expected prune-prep-complete" & goto failed)
)
if not exist "%WORK%\inputs\netkvm\netkvm.inf" (call :note "Missing NetKVM input" & goto failed)
call :inventory before || goto failed
findstr /i /r /c:"EditionID *REG_SZ *IoTEnterpriseS *$" "%JOB%\before-version.txt" >nul || (call :note "Wrong edition" & goto failed)
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\before-packages.txt" >nul
if errorlevel 2 goto failed
if not errorlevel 1 (call :note "Pending package state" & goto failed)
if exist "%OFF%\Windows\WinSxS\pending.xml" (call :note "pending.xml present" & goto failed)
call :sshstate before-ssh || goto failed
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\before-ssh.txt" >nul || goto failed
>"%WORK%\offline-source.txt" echo prune-extra-in-progress
>"%JOB%\checkpoint.txt" echo preflight-complete
call :fixedpoint || goto failed
>>"%JOB%\checkpoint.txt" echo START netkvm
call :exec dism %DOP% /Image:"%OFF%" /Add-Driver /Driver:"%WORK%\inputs\netkvm\netkvm.inf" || goto failed
>>"%JOB%\checkpoint.txt" echo DONE netkvm
if exist "%JOB%\reboot-required.txt" (call :note "Reboot requested; stop for review" & goto failed)
call :inventory after || goto failed
call :deepinventory after || goto failed
call :sshstate after-ssh || goto failed
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\after-ssh.txt" >nul || goto failed
findstr /i /c:"netkvm.inf" "%JOB%\after-drivers.txt" >nul || (call :note "NetKVM missing from driver inventory" & goto failed)
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\after-packages.txt" >nul
if errorlevel 2 goto failed
if not errorlevel 1 (call :note "Pending package state; review before next pass" & goto failed)
if exist "%OFF%\Windows\WinSxS\pending.xml" (call :note "pending.xml present" & goto failed)
>"%WORK%\offline-source.txt" echo prune-extra-complete
>>"%JOB%\checkpoint.txt" echo extra-pass-complete
>"%JOB%\next.txt" echo Collect component-report; no resetbase, capture or deployment yet.
goto success

:reference
set "SOURCE=%ART%\vanilla-candidate.wim"
goto deploycommon
:deployfinal
set "SOURCE=%ART%\pruned-final.wim"
goto deploycommon
:deploynext
set "SOURCE=%ART%\pruned-next.wim"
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
if /i "%STAGE%"=="deploy-final" goto provision
if exist "%WORK%\inputs\drivers\*.inf" goto inject
for /r "%WORK%\inputs\drivers" %%F in (*.inf) do if exist "%%~fF" goto inject
goto provision
:inject
call :exec dism %DOP% /Image:W:\ /Add-Driver /Driver:"%WORK%\inputs\drivers" /Recurse || goto failed
:provision
if /i "%STAGE%"=="deploy-final" goto bootfiles
mkdir W:\Windows\Setup\Scripts 2>nul
copy /y "%WORK%\guest\validate.ps1" W:\Windows\Setup\Scripts\winarm-validate.ps1 >>"%JOB%\console.log" || goto failed
if /i not "%STAGE%"=="reference" (
  copy /y "%WORK%\guest\configure-ssh.ps1" W:\Windows\Setup\Scripts\winarm-configure-ssh.ps1 >>"%JOB%\console.log" || goto failed
  if exist "%WORK%\config\ssh-public-key.pub" copy /y "%WORK%\config\ssh-public-key.pub" W:\Windows\Setup\Scripts\winarm-ssh.pub >>"%JOB%\console.log"
)
:bootfiles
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
:factorycapture
if exist "%ART%\pruned-final.wim" goto failed
if exist "%ART%\pruned-final.wim.partial.wim" goto failed
call :refvolume || goto failed
if not exist W:\factory\WINARM-FACTORY.ID goto failed
findstr /x /c:"WINARM-FACTORY-V1" W:\factory\WINARM-FACTORY.ID >nul || goto failed
if not exist W:\factory\ready-to-seal.txt goto failed
findstr /i /x /c:"ImageState=IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE" W:\Windows\Setup\State\State.ini >nul || (echo Sysprep generalization not proven & goto failed)
if exist W:\Users\dev goto failed
if exist W:\ProgramData\ssh\ssh_host_*_key goto failed
if exist W:\Windows\Panther\unattend.xml goto failed
if exist W:\Windows\WinSxS\pending.xml goto failed
call :exec dism %DOP% /Image:W:\ /Get-Packages /Format:Table || goto failed
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\last.txt" >nul && goto failed
mkdir "%JOB%\factory" 2>nul
copy /y W:\factory\*.log "%JOB%\factory\" || goto failed
copy /y W:\factory\*.txt "%JOB%\factory\" || goto failed
if exist W:\ProgramData\WinArm\runtime\finish.log copy /y W:\ProgramData\WinArm\runtime\finish.log "%JOB%\factory\" || goto failed
if exist W:\ProgramData\WinArm\runtime\runtime.json copy /y W:\ProgramData\WinArm\runtime\runtime.json "%JOB%\factory\" || goto failed
rem Exclude only our own transient inputs and logs, after copying evidence to WORK.
rem Keep the factory marker until capture succeeds; exclude directory via capture config.
>"%JOB%\capture.ini" echo [ExclusionList]
>>"%JOB%\capture.ini" echo \factory
>>"%JOB%\capture.ini" echo \ProgramData\WinArm
>>"%JOB%\capture.ini" echo \pagefile.sys
>>"%JOB%\capture.ini" echo \hiberfil.sys
>>"%JOB%\capture.ini" echo \swapfile.sys
>>"%JOB%\capture.ini" echo \System Volume Information
>>"%JOB%\capture.ini" echo \$Recycle.Bin
>>"%JOB%\capture.ini" echo \Windows\CSC
>>"%JOB%\capture.ini" echo \Windows\Temp\*
>>"%JOB%\capture.ini" echo \Windows\Setup\Scripts\winarm-ssh.pub
>>"%JOB%\capture.ini" echo \Windows\Setup\Scripts\winarm-configure-ssh.ps1
>>"%JOB%\capture.ini" echo \Windows\Setup\Scripts\winarm-validate.ps1
>>"%JOB%\capture.ini" echo \$ntfs.log
>>"%JOB%\capture.ini" echo \RECYCLER
call :exec dism %DOP% /Capture-Image /ImageFile:"%ART%\pruned-final.wim.partial.wim" /CaptureDir:W:\ /Name:"WinARM prefinalized ARM64" /Compress:max /ConfigFile:"%JOB%\capture.ini" /CheckIntegrity /Verify || goto failed
call :exec "%WIMLIB%" verify "%ART%\pruned-final.wim.partial.wim" || goto failed
call :exec "%WIMLIB%" info "%ART%\pruned-final.wim.partial.wim" || goto failed
move "%ART%\pruned-final.wim.partial.wim" "%ART%\pruned-final.wim" || goto failed
>"%ART%\pruned-final.experimental.txt" echo Generalized factory WIM; clean deployment acceptance required.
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
:note
echo %~1
>>"%JOB%\console.log" echo [%date% %time%] %~1
exit /b 0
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
:fixedpoint
set "FP_PASS=0"
set "FP_INDEX=0"
if not exist "%WORK%\config\extra-capabilities.txt" exit /b 1
if not exist "%WORK%\config\extra-features.txt" exit /b 1
>"%JOB%\removal-permanent.txt" type nul
>"%JOB%\removal-attempts.txt" type nul
if "%RESUME_EXTRA%"=="1" (
  >>"%JOB%\removal-permanent.txt" echo capability Microsoft.Windows.Sense.Client~~~~
  >>"%JOB%\removal-attempts.txt" echo Prior job proved permanent Sense rejection; retained.
)
:fppass
set /a FP_PASS+=1 >nul
if %FP_PASS% GTR 32 (call :note "Fixed-point pass limit exceeded" & exit /b 1)
set "FP_CHANGED=0"
>"%JOB%\removal-pass-%FP_PASS%.txt" echo Pass %FP_PASS%
call :note "Starting removal pass %FP_PASS%"
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\extra-capabilities.txt") do (
  call :fpitem capability "%%P" || exit /b 1
)
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\extra-features.txt") do (
  call :fpitem feature "%%P" || exit /b 1
)
rem A successful removal may still require online finalization.
if exist "%JOB%\reboot-required.txt" (call :note "Removal requested reboot; stop for review" & exit /b 1)
if exist "%OFF%\Windows\WinSxS\pending.xml" (call :note "pending.xml present" & exit /b 1)
call :exec dism %DOP% /Image:"%OFF%" /Get-Packages /Format:Table || exit /b 1
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\last.txt" >nul
if errorlevel 2 exit /b 1
if not errorlevel 1 (call :note "Pending package state detected" & exit /b 1)
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /CheckHealth || exit /b 1
findstr /i /c:"No component store corruption detected." "%JOB%\last.txt" >nul || exit /b 1
>>"%JOB%\removal-pass-%FP_PASS%.txt" echo Observed state changes: %FP_CHANGED%
if not "%FP_CHANGED%"=="0" goto fppass
>>"%JOB%\checkpoint.txt" echo fixed-point-reached pass %FP_PASS%
call :note "Fixed point reached; retained and unverified items are listed in removal-pass-%FP_PASS%.txt"
exit /b 0

:fpitem
set /a FP_INDEX+=1 >nul
call :fpquery %1 "%~2" || exit /b 1
set "FP_BEFORE=%FP_STATE%"
findstr /i /x /l /c:"%~1 %~2" "%JOB%\removal-permanent.txt" >nul
if errorlevel 2 exit /b 1
if not errorlevel 1 (
  call :fplog %1 "%~2" blocked-permanent %FP_STATE%
  exit /b 0
)
if "%FP_STATE%"=="absent" (
  call :fplog %1 "%~2" already-absent %FP_STATE%
  exit /b 0
)
set "FP_LOG=%JOB%\remove-%FP_INDEX%.log"
if /i "%~1"=="capability" (
  call :exec dism /English /ScratchDir:"%TEMP%" /LogPath:"%FP_LOG%" /Image:"%OFF%" /Remove-Capability /CapabilityName:"%~2"
) else (
  call :exec dism /English /ScratchDir:"%TEMP%" /LogPath:"%FP_LOG%" /Image:"%OFF%" /Disable-Feature /FeatureName:"%~2" /Remove
)
set "FP_RC=%RC%"
copy /y "%JOB%\last.txt" "%JOB%\remove-%FP_INDEX%-stdout.txt" >nul || exit /b 1
if "%FP_RC%"=="3010" (call :note "Reboot required during removal" & exit /b 1)
if exist "%OFF%\Windows\WinSxS\pending.xml" (call :note "pending.xml appeared during removal" & exit /b 1)
if not "%FP_RC%"=="0" if not "%FP_RC%"=="-2146498523" (call :note "Unexpected removal failure: %FP_RC%" & exit /b 1)
call :fpquery %1 "%~2" || exit /b 1
if not "%FP_RC%"=="0" goto fpblocked
if "%FP_STATE%"=="present" (call :note "Removal returned success but component remains enabled/installed" & exit /b 1)
if not "%FP_BEFORE%"=="%FP_STATE%" set /a FP_CHANGED+=1 >nul
if "%FP_STATE%"=="absent" (
  call :fplog %1 "%~2" verified-absent %FP_STATE%
  exit /b 0
)
call :fplog %1 "%~2" disabled-payload-unverified %FP_STATE%
exit /b 0

:fpblocked
if not "%FP_BEFORE%"=="%FP_STATE%" (call :note "Rejected removal changed component state; stop for review" & exit /b 1)
if not exist "%FP_LOG%" exit /b 1
findstr /i /l /c:"Permanent package cannot be uninstalled:" "%FP_LOG%" >nul
if errorlevel 2 exit /b 1
if not errorlevel 1 (
  >>"%JOB%\removal-permanent.txt" echo %~1 %~2
  call :fplog %1 "%~2" blocked-permanent %FP_STATE%
  exit /b 0
)
call :fplog %1 "%~2" deferred-0x800f0825 %FP_STATE%
exit /b 0

:fpquery
set "FP_STATE="
if /i "%~1"=="capability" (
  call :exec dism %DOP% /Image:"%OFF%" /Get-CapabilityInfo /CapabilityName:"%~2" || exit /b 1
  findstr /i /r /c:"^ *State *: *Not Present *$" "%JOB%\last.txt" >nul && set "FP_STATE=absent"
  findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\last.txt" >nul && set "FP_STATE=present"
) else (
  call :exec dism %DOP% /Image:"%OFF%" /Get-FeatureInfo /FeatureName:"%~2" || exit /b 1
  findstr /i /r /c:"^ *State *: *Disabled with Payload Removed *$" "%JOB%\last.txt" >nul && set "FP_STATE=absent"
  findstr /i /r /c:"^ *State *: *Disabled *$" "%JOB%\last.txt" >nul && set "FP_STATE=disabled"
  findstr /i /r /c:"^ *State *: *Enabled *$" "%JOB%\last.txt" >nul && set "FP_STATE=present"
)
if not defined FP_STATE (call :note "Unknown or pending component state" & exit /b 1)
exit /b 0

:fplog
>>"%JOB%\removal-attempts.txt" echo Pass %FP_PASS% %~1 %~2 %~3 state=%~4
>>"%JOB%\removal-pass-%FP_PASS%.txt" echo %~1 %~2 %~3 state=%~4
>>"%JOB%\checkpoint.txt" echo Pass %FP_PASS% %~1 %~2 %~3
exit /b 0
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

:finalizeoffline
rem Experimental continuation of existing derivative, never modifies canonical or existing pruned WIM.
if not exist "%ART%\vanilla-updated.wim" goto failed
if not exist "%ART%\master.json" goto failed
if not exist "%ART%\pruned.wim" goto failed
if not exist "%OFF%\Windows\System32\config\SYSTEM" goto failed
if exist "%ART%\pruned-next.wim" goto failed
if exist "%ART%\pruned-next.wim.partial.wim" goto failed
set "ORIGIN="
set /p "ORIGIN="<"%WORK%\offline-source.txt"
if not "%ORIGIN%"=="cleanup-complete" if not "%ORIGIN%"=="cleanup-in-progress" goto failed
call :inventory before || goto failed
call :finalchecks before || goto failed
>"%WORK%\offline-source.txt" echo finalize-offline-in-progress
>"%JOB%\checkpoint.txt" echo final-preflight-complete
for /f "usebackq eol=# delims=" %%P in ("%WORK%\config\late-capabilities.txt") do (
  call :prepcap "%%P" || goto failed
  call :finalcapcheck "%%P" || goto failed
)
call :inventory after || goto failed
call :finalchecks after || goto failed
call :offlineprofile || goto failed
>>"%JOB%\checkpoint.txt" echo offline-profile-complete
rem Do not repeat ResetBase or pretend the old offline health discrepancy is resolved.
call :capture "%OFF%" "%ART%\pruned-next.wim" || goto failed
>"%ART%\pruned-next.experimental.txt" echo Experimental derivative; online DISM and SFC on a clean new instance are mandatory.
>"%WORK%\offline-source.txt" echo finalize-offline-complete
>>"%JOB%\checkpoint.txt" echo final-capture-complete
goto success

:finalcapcheck
call :exec dism %DOP% /Image:"%OFF%" /Get-CapabilityInfo /CapabilityName:"%~1" || exit /b 1
findstr /i /r /c:"^ *State *: *Not Present *$" "%JOB%\last.txt" >nul || exit /b 1
exit /b 0

:finalchecks
findstr /i /r /c:"EditionID *REG_SZ *IoTEnterpriseS *$" "%JOB%\%~1-version.txt" >nul || exit /b 1
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\%~1-Packages.txt" >nul
if errorlevel 2 exit /b 1
if not errorlevel 1 exit /b 1
if exist "%OFF%\Windows\WinSxS\pending.xml" exit /b 1
if exist "%JOB%\reboot-required.txt" exit /b 1
call :sshstate %~1-ssh || exit /b 1
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\%~1-ssh.txt" >nul || exit /b 1
findstr /i /c:"netkvm.inf" "%JOB%\%~1-drivers.txt" >nul || exit /b 1
exit /b 0

:offlineprofile
reg load HKLM\WINARM_FINALSYSTEM "%OFF%\Windows\System32\config\SYSTEM" >>"%JOB%\console.log" 2>&1 || exit /b 1
set "PROFILE_BAD=0"
set "PROFILE_SEEN=0"
reg query HKLM\WINARM_FINALSYSTEM >"%JOB%\profile-keys.txt" 2>&1 || set "PROFILE_BAD=1"
for /f "tokens=*" %%K in ('findstr /r /i "ControlSet[0-9][0-9][0-9]$" "%JOB%\profile-keys.txt"') do call :profilecontrol "%%K"
reg unload HKLM\WINARM_FINALSYSTEM >>"%JOB%\console.log" 2>&1 || exit /b 1
if not "%PROFILE_SEEN%"=="1" exit /b 1
if not "%PROFILE_BAD%"=="0" exit /b 1
exit /b 0

:profilecontrol
set "PROFILE_SEEN=1"
rem REG_MULTI_SZ empty list, not a string containing a pagefile path.
>"%JOB%\memory.reg" echo REGEDIT4
>>"%JOB%\memory.reg" echo.
>>"%JOB%\memory.reg" echo [%~1\Control\Session Manager\Memory Management]
>>"%JOB%\memory.reg" echo "PagingFiles"=hex^(7^):00,00,00,00
>>"%JOB%\memory.reg" echo.
>>"%JOB%\memory.reg" echo [%~1\Control\CrashControl]
>>"%JOB%\memory.reg" echo "CrashDumpEnabled"=dword:00000000
>>"%JOB%\memory.reg" echo.
>>"%JOB%\memory.reg" echo [%~1\Control\Power]
>>"%JOB%\memory.reg" echo "HibernateEnabled"=dword:00000000
>>"%JOB%\memory.reg" echo "HibernateEnabledDefault"=dword:00000000
>>"%JOB%\memory.reg" echo.
>>"%JOB%\memory.reg" echo [%~1\Control\Session Manager\Power]
>>"%JOB%\memory.reg" echo "HiberbootEnabled"=dword:00000000
>>"%JOB%\memory.reg" echo.
rem reg query emits HKEY_LOCAL_MACHINE, required by REGEDIT4.
call :exec reg import "%JOB%\memory.reg" || set "PROFILE_BAD=1"
call :exec reg query "%~1\Control\Session Manager\Memory Management" /v PagingFiles || set "PROFILE_BAD=1"
for %%S in (WSearch Spooler DiagTrack CDPSvc wuauserv) do call :profileservice "%~1" "%%S"
exit /b 0

:profileservice
reg query "%~1\Services\%~2" /v Start >nul 2>&1 || (call :note "Expected service absent or inaccessible: %~2" & set "PROFILE_BAD=1" & exit /b 0)
call :exec reg add "%~1\Services\%~2" /v Start /t REG_DWORD /d 4 /f || set "PROFILE_BAD=1"
call :exec reg query "%~1\Services\%~2" /v Start || set "PROFILE_BAD=1"
exit /b 0


:cleanup
call :note "Cleanup existing derivative only; master WIM untouched"
if not exist "%ART%\vanilla-updated.wim" (call :note "Missing master WIM" & goto failed)
if not exist "%ART%\master.json" (call :note "Missing master evidence" & goto failed)
if not exist "%OFF%\Windows\System32\config\SYSTEM" (call :note "Missing offline SYSTEM hive" & goto failed)
if not exist "%WORK%\offline-source.txt" (call :note "Missing source marker" & goto failed)
set "ORIGIN="
set /p "ORIGIN="<"%WORK%\offline-source.txt"
if not "%ORIGIN%"=="prune-extra-complete" (call :note "Wrong source marker for cleanup" & goto failed)
call :inventory before || goto failed
call :cleanupverify before || goto failed
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /AnalyzeComponentStore || goto failed
copy /y "%JOB%\last.txt" "%JOB%\before-store.txt" >nul || goto failed
if exist "%JOB%\reboot-required.txt" goto failed
>"%WORK%\offline-source.txt" echo cleanup-in-progress
>"%JOB%\checkpoint.txt" echo cleanup-preflight-complete
call :note "Starting component cleanup with ResetBase on derivative"
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /StartComponentCleanup /ResetBase || goto failed
copy /y "%JOB%\last.txt" "%JOB%\cleanup-result.txt" >nul || goto failed
>>"%JOB%\checkpoint.txt" echo cleanup-command-complete
if exist "%JOB%\reboot-required.txt" (call :note "Cleanup requires reboot; stop for review" & goto failed)
call :inventory after || goto failed
call :cleanupverify after || goto failed
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /ScanHealth || goto failed
copy /y "%JOB%\last.txt" "%JOB%\after-scanhealth.txt" >nul || goto failed
findstr /i /c:"No component store corruption detected." "%JOB%\after-scanhealth.txt" >nul || goto failed
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /AnalyzeComponentStore || goto failed
copy /y "%JOB%\last.txt" "%JOB%\after-store.txt" >nul || goto failed
if exist "%JOB%\reboot-required.txt" goto failed
if exist "%OFF%\Windows\WinSxS\pending.xml" goto failed
>"%WORK%\offline-source.txt" echo cleanup-complete
>>"%JOB%\checkpoint.txt" echo cleanup-complete
>"%JOB%\next.txt" echo Review before and after store reports. No capture or target deployment.
goto success

:cleanupverify
findstr /i /r /c:"EditionID *REG_SZ *IoTEnterpriseS *$" "%JOB%\%~1-version.txt" >nul || (call :note "Wrong edition" & exit /b 1)
findstr /i /c:"Install Pending" /c:"Uninstall Pending" "%JOB%\%~1-Packages.txt" >nul
if errorlevel 2 exit /b 1
if not errorlevel 1 (call :note "Pending package state" & exit /b 1)
if exist "%OFF%\Windows\WinSxS\pending.xml" (call :note "pending.xml present" & exit /b 1)
call :exec dism %DOP% /Image:"%OFF%" /Cleanup-Image /CheckHealth || exit /b 1
findstr /i /c:"No component store corruption detected." "%JOB%\last.txt" >nul || exit /b 1
call :sshstate %~1-ssh || exit /b 1
findstr /i /r /c:"^ *State *: *Installed *$" "%JOB%\%~1-ssh.txt" >nul || exit /b 1
if not exist "%OFF%\Windows\System32\OpenSSH\sshd.exe" exit /b 1
findstr /i /c:"netkvm.inf" "%JOB%\%~1-drivers.txt" >nul || exit /b 1
exit /b 0
