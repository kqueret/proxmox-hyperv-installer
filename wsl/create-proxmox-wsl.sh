#!/bin/bash
# Build a Proxmox VE 9 (Debian 13 "trixie") rootfs for WSL2.
#
# Same base as create-targz.sh (mmdebstrap, Debian WSL linux_files), plus the
# Proxmox VE no-subscription repository and the PVE userland — without the
# Proxmox kernel, firmware or bootloader (WSL brings its own kernel).
#
# Output: out/Proxmox-VE_WSL_AMD64.wsl (+ .sha256sum)
#
# Install on Windows:
#   wsl --install --from-file Proxmox-VE_WSL_AMD64.wsl --name Proxmox-VE
# or
#   wsl --import Proxmox-VE C:\WSL\Proxmox-VE Proxmox-VE_WSL_AMD64.wsl

set -euo pipefail

BUILDIR=$(cd "$(dirname "$0")" && pwd)
PVEFILES="$BUILDIR/linux_files/proxmox"
OUTDIR="${OUTDIR:-$BUILDIR/out}"
WORKDIR="${WORKDIR:-$BUILDIR/rootfs-pve}"
DIST="trixie"
ROOT="$WORKDIR/$DIST"
IMAGE="$OUTDIR/Proxmox-VE_WSL_AMD64.wsl"

PVE_PACKAGES=(
	pve-manager qemu-server pve-container pve-qemu-kvm lxc-pve lxcfs
	proxmox-archive-keyring ifupdown2 postfix skopeo
	systemd-sysv libpam-systemd libnss-systemd dbus
	openssh-server bash-completion uuid-runtime psmisc gnupg
	iproute2 iputils-ping curl less nano
)

mounted=()
cleanup() {
	set +e
	for ((i = ${#mounted[@]} - 1; i >= 0; i--)); do
		sudo umount -l "${mounted[$i]}"
	done
	[ "${KEEP_ROOTFS:-0}" = 1 ] || sudo rm -rf "$WORKDIR"
}
trap cleanup EXIT

CHROOT_ENV=(/usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root
	LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive)
# With network: only for apt-get update / download.
in_chroot_net() { sudo chroot "$ROOT" "${CHROOT_ENV[@]}" "$@"; }
# Everything else runs in a private, empty network namespace: a chroot shares
# the build host's network, and some maintainer scripts (ifupdown2 runs
# `ifreload -a`) would otherwise reconfigure the host's — i.e. every WSL
# distro's — interfaces.
in_chroot() { sudo unshare --net chroot "$ROOT" "${CHROOT_ENV[@]}" "$@"; }

mkdir -p "$OUTDIR"
sudo rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"

# 1. Debian base — identical to the upstream Debian WSL image.
sudo mmdebstrap --arch amd64 \
	--include=sudo,locales,libpam-systemd,dbus,ca-certificates \
	"$DIST" "$ROOT" "$BUILDIR/linux_files/debian.sources"

# 2. Chroot environment for package maintainer scripts.
for m in proc sys dev dev/pts; do
	sudo mount --bind "/$m" "$ROOT/$m"
	mounted+=("$ROOT/$m")
done
sudo cp /etc/resolv.conf "$ROOT/etc/resolv.conf"
# Do not start services inside the chroot.
printf '#!/bin/sh\nexit 101\n' | sudo tee "$ROOT/usr/sbin/policy-rc.d" >/dev/null
sudo chmod 755 "$ROOT/usr/sbin/policy-rc.d"

# 3. Proxmox VE repository and apt policy.
sudo install -m 644 "$PVEFILES/proxmox-archive-keyring-trixie.gpg" \
	"$ROOT/usr/share/keyrings/proxmox-archive-keyring.gpg"
sudo install -m 644 "$PVEFILES/pve.sources" "$ROOT/etc/apt/sources.list.d/pve.sources"
sudo install -m 644 "$PVEFILES/apt-preferences" "$ROOT/etc/apt/preferences.d/pve-wsl"
sudo install -m 644 "$PVEFILES/apt-no-recommends.conf" "$ROOT/etc/apt/apt.conf.d/90pve-wsl-no-recommends"

# postfix: local delivery only (port 25 is shared with the other WSL distros).
in_chroot debconf-set-selections <<'EOF'
postfix postfix/main_mailer_type select Local only
postfix postfix/mailname string pve.localdomain
EOF

# The node name at build time; pve-wsl-init rewrites /etc/hosts at boot.
echo pve | sudo tee "$ROOT/etc/hostname" >/dev/null
printf '127.0.0.1\tlocalhost\n127.0.1.1\tpve.localdomain pve\n' | sudo tee "$ROOT/etc/hosts" >/dev/null

in_chroot_net apt-get update
in_chroot_net apt-get install -y --no-install-recommends --download-only "${PVE_PACKAGES[@]}"
in_chroot apt-get install -y --no-install-recommends "${PVE_PACKAGES[@]}"
in_chroot apt-get clean

# 4. WSL integration (upstream files + Proxmox specific ones).
sudo install -m 644 "$BUILDIR/linux_files/profile" "$ROOT/etc/profile"
sudo install -m 644 "$PVEFILES/wsl.conf" "$ROOT/etc/wsl.conf"
sudo install -m 644 "$PVEFILES/wsl-distribution.conf" "$ROOT/etc/wsl-distribution.conf"
sudo install -d "$ROOT/usr/lib/wsl" "$ROOT/usr/lib/pve-wsl"
sudo install -m 755 "$PVEFILES/oobe.sh" "$ROOT/usr/lib/wsl/oobe.sh"
if [ -f "$ROOT/usr/share/pve-manager/images/favicon.ico" ]; then
	sudo install -m 644 "$ROOT/usr/share/pve-manager/images/favicon.ico" "$ROOT/usr/lib/wsl/proxmox_logo.ico"
else
	sudo install -m 644 "$BUILDIR/pictures/debian_logo.ico" "$ROOT/usr/lib/wsl/proxmox_logo.ico"
fi
sudo install -m 755 "$PVEFILES/pve-wsl-init" "$PVEFILES/pve-wsl-firstboot" "$ROOT/usr/lib/pve-wsl/"
sudo install -m 644 "$PVEFILES/pve-wsl-init.service" "$PVEFILES/pve-wsl-firstboot.service" "$ROOT/etc/systemd/system/"
sudo install -m 644 "$PVEFILES/interfaces" "$ROOT/etc/network/interfaces"
# ifupdown2's postinst leaves an interfaces.new declaring lo/eth0, which
# pvenetcommit.service would apply at boot: drop it.
sudo rm -f "$ROOT/etc/network/interfaces.new"

in_chroot /bin/bash -c "echo 'en_US.UTF-8 UTF-8' >> /etc/locale.gen && locale-gen"
in_chroot update-locale LANG=en_US.UTF-8

sudo install -m 644 "$PVEFILES/sysctl-10-pve.conf" "$ROOT/etc/sysctl.d/10-pve.conf"

# Unprivileged containers: root needs subordinate ids.
grep -q '^root:' "$ROOT/etc/subuid" 2>/dev/null || echo 'root:100000:65536' | sudo tee -a "$ROOT/etc/subuid" >/dev/null
grep -q '^root:' "$ROOT/etc/subgid" 2>/dev/null || echo 'root:100000:65536' | sudo tee -a "$ROOT/etc/subgid" >/dev/null

# postfix: no SMTP listener at all, sendmail(1) pickup is enough for PVE mails.
sudo sed -i 's/^\(smtp \+inet .*\)$/#\1/' "$ROOT/etc/postfix/master.cf"

# 5. Services.
in_chroot systemctl enable pve-wsl-init.service pve-wsl-firstboot.service
sudo install -d "$ROOT/etc/systemd/system/lxcfs.service.d"
sudo install -m 644 "$PVEFILES/lxcfs-wsl.conf" "$ROOT/etc/systemd/system/lxcfs.service.d/wsl.conf"
# sshd (pulled in by pveproxy's Wants=) would listen on :22 of the network
# namespace shared by all WSL distros; not needed for a single node.
# rpcbind (:111) likewise. Unmask to use them.
in_chroot systemctl mask ssh.service ssh.socket rpcbind.service rpcbind.socket
# pve-firewall cannot work on the WSL kernel (no ebtables) and switches the
# iptables alternative to legacy, leaving legacy tables in the netfilter state
# shared with the other distros (Docker uses nftables).
in_chroot systemctl mask pve-firewall.service
# WSL owns the clock, hardware and kernel.
in_chroot systemctl mask systemd-timesyncd.service 2>/dev/null || true
in_chroot systemctl mask smartmontools.service 2>/dev/null || true

# 6. Strip per-machine state.
sudo rm -f "$ROOT/usr/sbin/policy-rc.d" "$ROOT/etc/resolv.conf"
sudo rm -f "$ROOT"/etc/ssh/ssh_host_*
sudo truncate -s 0 "$ROOT/etc/machine-id"
sudo rm -f "$ROOT/var/lib/dbus/machine-id"
sudo rm -rf "$ROOT"/var/lib/apt/lists/* "$ROOT"/var/cache/apt/*.bin "$ROOT"/var/log/*.log "$ROOT"/tmp/*
# pmxcfs database and certificates must be created on the target, at first boot.
sudo rm -rf "$ROOT"/var/lib/pve-cluster/* "$ROOT"/etc/pve/* 2>/dev/null || true

for ((i = ${#mounted[@]} - 1; i >= 0; i--)); do sudo umount -l "${mounted[$i]}"; done
mounted=()

# 7. Pack (.wsl is a gzipped tar of the rootfs).
(cd "$ROOT" && sudo tar --numeric-owner --xattrs --acls --ignore-failed-read -czf "$IMAGE.tmp" .)
sudo chown "$(id -u):$(id -g)" "$IMAGE.tmp"
mv -f "$IMAGE.tmp" "$IMAGE"
sha256sum "$IMAGE" | awk '{print $1}' > "$IMAGE.sha256sum"
ls -lh "$IMAGE"
