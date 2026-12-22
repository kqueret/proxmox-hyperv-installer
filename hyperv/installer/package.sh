#!/bin/bash
# Builds the release zip: dist/ProxmoxHV-Installer-<version>.zip
# Install-Proxmox.exe must exist (launcher/build-launcher.cmd, on Windows or from WSL:
#   cmd.exe /c launcher\build-launcher.cmd  from a Windows copy of this folder).
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${1:?usage: package.sh <version>}
[ -f Install-Proxmox.exe ] || { echo "Install-Proxmox.exe missing: run launcher/build-launcher.cmd first" >&2; exit 1; }
mkdir -p dist
OUT="dist/ProxmoxHV-Installer-$VERSION.zip"
rm -f "$OUT"
python3 - "$OUT" <<'PY'
import sys, zipfile, os
out = sys.argv[1]
files = ['Install-Proxmox.exe', 'Install-Proxmox.cmd', 'ProxmoxInstaller.ps1', 'proxmox.ico', 'README.md']
for d in ('lib', 'guest'):
    for root, _, names in os.walk(d):
        files += [os.path.join(root, n) for n in sorted(names)]
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for f in files:
        z.write(f, os.path.join('ProxmoxHV-Installer', f))
PY
sha256sum "$OUT" | tee "$OUT.sha256"
