@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0rme-live-buffer-size-changer.ps1" -Action Configure %*
if errorlevel 1 pause
