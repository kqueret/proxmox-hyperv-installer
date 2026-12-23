<#
.SYNOPSIS
    Construit la release : dist\Install-Proxmox-<version>.exe (autonome) et
    dist\ProxmoxHV-Installer-<version>.zip (scripts en clair), plus leurs SHA256.

.DESCRIPTION
    Utilise le csc.exe du .NET Framework 4 fourni avec Windows : aucun SDK requis.
    Tous les fichiers de src\ sont embarques dans l'exe comme ressources "app/<chemin>".

    powershell -ExecutionPolicy Bypass -File build.ps1 -Version 0.1.0
#>
param([Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $root 'src'
$dist = Join-Path $root 'dist'
$obj = Join-Path $root 'obj'
New-Item -ItemType Directory -Force -Path $dist, $obj | Out-Null

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "csc.exe introuvable : $csc" }

# Fichiers embarques : tout src\ sauf les sorties locales.
$files = Get-ChildItem -Path $src -Recurse -File | Where-Object { $_.Extension -notin '.exe', '.zip' }
$rsp = New-Object System.Collections.Generic.List[string]
$rsp.AddRange([string[]]@('/nologo', '/target:winexe', '/optimize+', '/codepage:65001',
        "/win32manifest:`"$root\launcher\app.manifest`"", "/win32icon:`"$src\proxmox.ico`"",
        '/reference:System.Windows.Forms.dll', "/out:`"$dist\Install-Proxmox-$Version.exe`""))
foreach ($f in $files) {
    $rel = $f.FullName.Substring($src.Length + 1).Replace('\', '/')
    $rsp.Add("/resource:`"$($f.FullName)`",app/$rel")
}
$info = Join-Path $obj 'LauncherInfo.cs'
[IO.File]::WriteAllText($info, "static partial class LauncherInfo { public const string Version = `"$Version`"; }`r`n")
$rsp.Add("`"$root\launcher\Launcher.cs`""); $rsp.Add("`"$info`"")
$rspFile = Join-Path $obj 'csc.rsp'
[IO.File]::WriteAllLines($rspFile, $rsp)

& $csc "@$rspFile"
if ($LASTEXITCODE -ne 0) { throw "csc a echoue ($LASTEXITCODE)" }
Write-Host "exe : $dist\Install-Proxmox-$Version.exe ($($files.Count) fichiers embarques)"

# Zip : les memes scripts, en clair, pour qui veut les lire avant de lancer quoi que ce soit.
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$zip = Join-Path $dist "ProxmoxHV-Installer-$Version.zip"
if (Test-Path $zip) { Remove-Item $zip }
$z = [IO.Compression.ZipFile]::Open($zip, 'Create')
try {
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($src.Length + 1).Replace('\', '/')
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $f.FullName, "ProxmoxHV-Installer/$rel")
    }
    foreach ($doc in 'README.md', 'LICENSE') {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, (Join-Path $root $doc), "ProxmoxHV-Installer/$doc")
    }
} finally { $z.Dispose() }
Write-Host "zip : $zip"

foreach ($a in "Install-Proxmox-$Version.exe", "ProxmoxHV-Installer-$Version.zip") {
    $h = (Get-FileHash -Algorithm SHA256 (Join-Path $dist $a)).Hash.ToLower()
    [IO.File]::WriteAllText((Join-Path $dist "$a.sha256"), "$h  $a`n")
    Write-Host "$h  $a"
}
