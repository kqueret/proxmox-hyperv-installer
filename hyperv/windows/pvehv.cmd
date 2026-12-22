@echo off
rem Wrapper: lets "pvehv <command>" run regardless of the PowerShell execution policy.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0pvehv.ps1" %*
