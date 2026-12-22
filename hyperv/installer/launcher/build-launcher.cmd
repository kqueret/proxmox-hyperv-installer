@echo off
rem Compile Install-Proxmox.exe (lanceur sans console) avec le csc.exe du .NET Framework fourni par Windows.
cd /d "%~dp0"
"%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /optimize+ /win32manifest:app.manifest /win32icon:proxmox.ico /reference:System.Windows.Forms.dll /out:..\Install-Proxmox.exe Launcher.cs
