#!/bin/bash
# Run once by the Windows installer over SSH, inside the new Hyper-V VM, right after
# the Proxmox VE install (automatic mode) or by -Configure (native mode).
#   postinstall.sh [--network dhcp|keep] [--upgrade yes|no] [--no-subscription yes|no]
#
#   --network dhcp   vmbr0 switched from static to DHCP, in place (the installer froze
#                    the Default Switch lease, whose subnet changes on Windows restarts)
#   --network keep   network left as installed (intentional static address)
#
# Edits are made in place: other interfaces, bridges or VLANs defined in
# /etc/network/interfaces are kept. Safe to run twice.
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
[ "$NETWORK" = static ] && NETWORK=keep
case "$NETWORK" in dhcp|keep) ;; *) echo "bad --network $NETWORK" >&2; exit 2;; esac
export DEBIAN_FRONTEND=noninteractive
step() { echo "PVEHV-STEP: $*"; }
IFACES=/etc/network/interfaces
SRC=/etc/apt/sources.list.d

if [ "$NOSUB" = yes ]; then
    step "Repositories: pve-no-subscription, Ceph no-subscription"
    # PVE enterprise: unusable without a subscription (401), disabled.
    f=$SRC/pve-enterprise.sources
    if [ -f $f ]; then
        grep -q '^Enabled:' $f && sed -i 's/^Enabled:.*/Enabled: no/' $f || echo 'Enabled: no' >> $f
    fi
    cat > $SRC/pve-no-subscription.sources <<'EOF'
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
    # Ceph: same release, no-subscription component instead of enterprise. Also
    # re-enables a file disabled by earlier versions of this script.
    f=$SRC/ceph.sources
    if [ -f $f ] && grep -q 'enterprise.proxmox.com' $f; then
        sed -i -e 's#https://enterprise.proxmox.com/debian/#http://download.proxmox.com/debian/#' \
               -e 's/^Components: enterprise$/Components: no-subscription/' -e '/^Enabled: no$/d' $f
    fi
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

[ -f $IFACES.pvehv-orig ] || cp $IFACES $IFACES.pvehv-orig
# NIC names are pinned by MAC address by the Proxmox installer (50-pmx-*.link);
# the catch-all rename of earlier versions would clash with a second NIC.
if ls /usr/local/lib/systemd/network/50-pmx-*.link >/dev/null 2>&1; then
    rm -f /etc/systemd/network/10-pve-hv-nic0.link
fi

if [ "$NETWORK" = dhcp ]; then
    step "Network: vmbr0 static -> DHCP"
    # Within the "iface vmbr0 inet static" stanza only: switch to dhcp and drop
    # address/gateway. A stanza ends at the next line that is not indented.
    awk '
        /^iface vmbr0 inet static/ { print "iface vmbr0 inet dhcp"; in0 = 1; next }
        /^[^ \t]/                  { in0 = 0 }
        in0 && /^[ \t]+(address|gateway|netmask)[ \t]/ { next }
        { print }
    ' $IFACES > $IFACES.pvehv-tmp
    mv $IFACES.pvehv-tmp $IFACES
    rm -f $IFACES.new
    install -d /usr/lib/pve-hv
    install -m 755 pve-hv-hosts /usr/lib/pve-hv/
    install -m 644 pve-hv-hosts.service /etc/systemd/system/
    systemctl enable pve-hv-hosts.service
else
    step "Network: kept as installed"
fi

if ! grep -q '^iface vmbr1 ' $IFACES; then
    step "Network: vmbr1 NAT bridge for guests (10.111.0.0/24)"
    # Before the "source" line if there is one, so PVE keeps managing it.
    cat > /tmp/pvehv-vmbr1 <<'EOF'
# NAT bridge for guests, added by the Hyper-V installer: static IPs in
# 10.111.0.0/24, gateway 10.111.0.1, no MAC spoofing needed.
auto vmbr1
iface vmbr1 inet static
	address 10.111.0.1/24
	bridge-ports none
	bridge-stp off
	bridge-fd 0
	post-up   echo 1 > /proc/sys/net/ipv4/ip_forward
	post-up   iptables -t nat -C POSTROUTING -s 10.111.0.0/24 -o vmbr0 -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 10.111.0.0/24 -o vmbr0 -j MASQUERADE
	post-down iptables -t nat -D POSTROUTING -s 10.111.0.0/24 -o vmbr0 -j MASQUERADE 2>/dev/null || true
EOF
    if grep -q '^source ' $IFACES; then
        awk 'FNR == NR { add = add $0 "\n"; next }
             /^source / && !done { printf "%s\n", add; done = 1 }
             { print }' /tmp/pvehv-vmbr1 $IFACES > $IFACES.pvehv-tmp
        mv $IFACES.pvehv-tmp $IFACES
    else
        { echo; cat /tmp/pvehv-vmbr1; } >> $IFACES
    fi
    rm -f /tmp/pvehv-vmbr1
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
