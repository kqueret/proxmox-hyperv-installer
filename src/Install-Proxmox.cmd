@echo off
rem Proxmox VE pour Hyper-V - lance l'assistant (demande les droits administrateur).
rem Sans argument : interface graphique sans console. Avec arguments (-DryRun, -Unattended...) : console.
if "%~1"=="" (
  start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -STA -File "%~dp0ProxmoxInstaller.ps1"
  exit /b
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0ProxmoxInstaller.ps1" %*
