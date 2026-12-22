#!/bin/bash
# Run once by the Windows installer over SSH, right after the Proxmox VE
# automated installation, inside the new Hyper-V VM.
#   postinstall.sh [--network dhcp|static] [--upgrade yes|no] [--no-subscription yes|no]
set -euo pipefail
cd "$(dirname "$0")"
NETWORK=dhcp; UPGRADE=yes; NOSUB=yes
while [ $# -gt 0 ]; do
    case "$1" in
        --network) NETWORK=$2; shift 2;;
        --upgrade) UPGRADE=$2; shift 2;;
        --no-subscription) NOSUB=$2; shift 2;;
        *) echo "unknown option $1" >&2; exit 2;;
    esac
done
export DEBIAN_FRONTEND=noninteractive
step() { echo "PVEHV-STEP: $*"; }

if [ "$NOSUB" = yes ]; then
    step "Repositories: pve-no-subscription"
    for f in /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources; do
        [ -f "$f" ] && { grep -q '^Enabled:' "$f" && sed -i 's/^Enabled:.*/Enabled: no/' "$f" || echo 'Enabled: no' >> "$f"; }
    done
    cat > /etc/apt/sources.list.d/pve-no-subscription.sources <<SRC
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
SRC
fi

step "Package lists"
apt-get update
if [ "$UPGRADE" = yes ]; then
    step "System upgrade"
    apt-get -y -o Dpkg::Options::=--force-confold full-upgrade
fi
step "Hyper-V integration services (hyperv-daemons)"
apt-get install -y hyperv-daemons

step "Hyper-V drivers in the initramfs"
for m in hv_vmbus hv_storvsc hv_netvsc hv_utils; do
    grep -qx "$m" /etc/initramfs-tools/modules || echo "$m" >> /etc/initramfs-tools/modules
done

if [ "$NETWORK" = dhcp ]; then
    # The installer wrote the DHCP lease as a static address; the Hyper-V
    # Default Switch changes subnet when Windows restarts: switch to DHCP.
    step "Network: vmbr0 via DHCP, vmbr1 NAT 10.111.0.0/24"
    install -m 644 10-pve-hv-nic0.link /etc/systemd/network/10-pve-hv-nic0.link
    cp /etc/network/interfaces /etc/network/interfaces.pvehv-orig
    install -m 644 interfaces /etc/network/interfaces
    rm -f /etc/network/interfaces.new
    install -d /usr/lib/pve-hv
    install -m 755 pve-hv-hosts /usr/lib/pve-hv/
    install -m 644 pve-hv-hosts.service /etc/systemd/system/
    systemctl enable pve-hv-hosts.service
fi

step "Fallback EFI boot path"
echo 'grub-efi-amd64 grub2/force_efi_extra_removable boolean true' | debconf-set-selections
if [ -d /sys/firmware/efi ] && dpkg -l grub-efi-amd64-signed 2>/dev/null | grep -q ^ii; then
    grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=proxmox --uefi-secure-boot --force-extra-removable
    update-grub
fi
step "initramfs"
update-initramfs -u -k all
apt-get clean
step "Done"
