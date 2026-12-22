#!/bin/bash
# Runs once inside the freshly installed Proxmox VE (build time, in QEMU),
# from /root/pve-hv (this directory, copied over SSH). Ends by sealing the
# system and powering off.
set -euxo pipefail
cd "$(dirname "$0")"
export DEBIAN_FRONTEND=noninteractive

# Repositories: no-subscription instead of enterprise (no login prompt on apt).
for f in /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources; do
    [ -f "$f" ] && { grep -q '^Enabled:' "$f" || echo 'Enabled: no' >> "$f"; sed -i 's/^Enabled:.*/Enabled: no/' "$f"; }
done
cat > /etc/apt/sources.list.d/pve-no-subscription.sources <<SRC
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
SRC
apt-get update
apt-get -y full-upgrade
# Hyper-V integration: KVP (IP shown in Hyper-V Manager, data exchange), VSS, file copy.
apt-get install -y hyperv-daemons

# Hyper-V drivers in the initramfs (root disk is on hv_storvsc there).
for m in hv_vmbus hv_storvsc hv_netvsc hv_utils; do
    grep -qx "$m" /etc/initramfs-tools/modules || echo "$m" >> /etc/initramfs-tools/modules
done

# Network: hypervisor independent NIC name + DHCP bridge.
install -m 644 10-pve-hv-nic0.link /etc/systemd/network/10-pve-hv-nic0.link
install -m 644 interfaces /etc/network/interfaces
rm -f /etc/network/interfaces.new

# Boot helpers.
install -d /usr/lib/pve-hv
install -m 755 pve-hv-hosts pve-hv-firstboot pve-hv-kvp-publish /usr/lib/pve-hv/
install -m 644 pve-hv-hosts.service pve-hv-firstboot.service /etc/systemd/system/
systemctl enable pve-hv-hosts.service pve-hv-firstboot.service

# Removable-media EFI path (\EFI\BOOT\BOOTX64.EFI): a new Hyper-V VM has an
# empty boot NVRAM, the firmware falls back to that path. Signed shim + grub.
echo 'grub-efi-amd64 grub2/force_efi_extra_removable boolean true' | debconf-set-selections
if [ -d /sys/firmware/efi ]; then
    if dpkg -l grub-efi-amd64-signed 2>/dev/null | grep -q ^ii; then
        grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=proxmox --uefi-secure-boot --force-extra-removable
    else
        grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=proxmox --force-extra-removable
    fi
    update-grub
fi
update-initramfs -u -k all
ls -l /boot/efi/EFI/BOOT/ /boot/efi/EFI/proxmox/ || true

# Seal: remove everything that must be unique per installation.
apt-get clean
rm -rf /var/lib/apt/lists/*
rm -f /etc/ssh/ssh_host_*
# "uninitialized" = systemd first boot: new machine-id, and sshd-keygen.service
# recreates the host keys before ssh.service starts.
echo uninitialized > /etc/machine-id; rm -f /var/lib/dbus/machine-id
# ...but never stop at a console prompt (locale/keymap/timezone are set).
systemctl mask systemd-firstboot.service
rm -f /var/lib/dhcp/*.leases /var/lib/dhcp/dhclient* 2>/dev/null || true
journalctl --rotate; journalctl --vacuum-time=1s
find /var/log -type f -name '*.gz' -delete; find /var/log -type f -exec truncate -s 0 {} \;
rm -rf /var/lib/pve-hv /tmp/* /root/.bash_history
rm -rf /root/pve-hv
fstrim -av || true
sync
systemctl poweroff
