@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0RmeWdmReset.ps1" -Action Configure %*
if errorlevel 1 pause
