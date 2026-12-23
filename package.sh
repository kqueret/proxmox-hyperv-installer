#!/bin/bash
# From WSL: copy the sources to a Windows temp folder, run build.ps1 there, bring dist/ back.
#   ./package.sh 0.1.0   ->  dist/Install-Proxmox-0.1.0.exe, dist/ProxmoxHV-Installer-0.1.0.zip (+ .sha256)
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${1:?usage: package.sh <version>}
WTEMP=$(wslpath "$(cmd.exe /c 'echo %TEMP%' 2>/dev/null | tr -d '\r')")
W="$WTEMP/proxmoxhv-build-$$"
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
cp -r src launcher build.ps1 README.md LICENSE "$W/"
rm -f "$W"/src/*.exe
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$W/build.ps1")" -Version "$VERSION" | tr -d '\r'
mkdir -p dist
cp "$W"/dist/* dist/
ls -la dist
