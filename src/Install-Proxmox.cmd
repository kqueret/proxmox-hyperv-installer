@echo off
rem Proxmox VE for Hyper-V - starts the wizard (asks for administrator rights).
rem No argument: wizard without a console. With arguments (-Configure, -DryRun, -Unattended...): console.
if "%~1"=="" (
  start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -STA -File "%~dp0ProxmoxInstaller.ps1"
  exit /b
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0ProxmoxInstaller.ps1" %*
