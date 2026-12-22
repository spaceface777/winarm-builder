@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\factory\factory.ps1
if errorlevel 1 echo Factory failed. Do not capture. Review C:\factory\factory.log
