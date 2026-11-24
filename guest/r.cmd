@echo off
call "%~d0\guest\run.cmd"
if errorlevel 1 (echo Job failed. Shut down with wpeutil shutdown. & exit /b 1)
wpeutil shutdown
