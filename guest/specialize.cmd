@echo off
setlocal
set "L=%ProgramData%\WinArm\runtime"
if not exist "%L%" mkdir "%L%"
>"%L%\specialize-status.txt" echo running
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0specialize.ps1" >"%L%\specialize.log" 2>&1
set "RC=%errorlevel%"
>"%L%\specialize-status.txt" echo %RC%
rem Do not abort Windows Setup on provisioning error. Preserve console fallback.
exit /b 0
