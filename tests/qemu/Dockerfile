# Test bench: QEMU/KVM + OVMF (Secure Boot) + Proxmox auto-install assistant.
FROM debian:trixie
COPY proxmox-archive-keyring-trixie.gpg /usr/share/keyrings/proxmox-archive-keyring.gpg
RUN printf 'Types: deb\nURIs: http://download.proxmox.com/debian/pve\nSuites: trixie\nComponents: pve-no-subscription\nSigned-By: /usr/share/keyrings/proxmox-archive-keyring.gpg\n' > /etc/apt/sources.list.d/pve.sources \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      qemu-system-x86 qemu-utils ovmf proxmox-auto-install-assistant \
      ca-certificates curl socat python3 dosfstools mtools \
 && rm -rf /var/lib/apt/lists/*
