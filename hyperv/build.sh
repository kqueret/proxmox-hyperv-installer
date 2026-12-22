#!/bin/bash
# Build a ready-to-boot Proxmox VE disk for Hyper-V (Generation 2, UEFI,
# Secure Boot with the "Microsoft UEFI Certificate Authority" template).
#
#   ./build.sh            -> out/proxmox-hyperv.vhdx (+ .sha256)
#
# Everything runs in the pve-hv-builder container (QEMU/KVM, user-mode network):
# nothing is changed on the build host's network.
#
# Steps: official ISO -> automated install (answer file) -> first boot over SSH
# to adapt it to Hyper-V (guest/customize.sh) and seal it -> VHDX.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
PVE_ISO_VERSION="${PVE_ISO_VERSION:-9.3-1}"
ISO="iso/proxmox-ve_${PVE_ISO_VERSION}.iso"
SSH_PORT="${SSH_PORT:-12222}"

cd "$HERE"
mkdir -p iso build out

# 0. Builder image and ISO.
docker build --network host -q -t pve-hv-builder builder >/dev/null
if [ ! -f "$ISO" ]; then
    curl -fL -o "$ISO.part" "https://enterprise.proxmox.com/iso/proxmox-ve_${PVE_ISO_VERSION}.iso"
    mv "$ISO.part" "$ISO"
fi
sum=$(curl -fsS https://enterprise.proxmox.com/iso/SHA256SUMS | awk -v f="proxmox-ve_${PVE_ISO_VERSION}.iso" '$2==f {print $1}')
echo "$sum  $ISO" | sha256sum -c -

run() { docker run --rm --network host --device /dev/kvm -v "$HERE:/w" -w /w pve-hv-builder "$@"; }

# 1. Automated installation.
rm -f build/pve-auto.iso build/disk.qcow2
run proxmox-auto-install-assistant validate-answer build/answer.toml
run proxmox-auto-install-assistant prepare-iso "$ISO" --fetch-from iso \
    --answer-file build/answer.toml --output build/pve-auto.iso --tmp build
run build/run-install.sh

# 2. First boot: adapt to Hyper-V and seal (customize.sh powers the VM off).
run build/run-customize.sh "$SSH_PORT"

# 3. Convert. Hyper-V wants VHDX; dynamic, so only used blocks take space.
rm -f out/proxmox-hyperv.vhdx
run qemu-img convert -p -O vhdx -o subformat=dynamic build/disk.qcow2 out/proxmox-hyperv.vhdx
(cd out && sha256sum proxmox-hyperv.vhdx > proxmox-hyperv.vhdx.sha256)
ls -lh out/
