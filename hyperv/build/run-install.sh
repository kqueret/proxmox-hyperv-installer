#!/bin/bash
# Runs inside pve-hv-builder: automated Proxmox install onto disk.qcow2 (UEFI + Secure Boot, MS keys).
set -eu
cd /w/build
qemu-img create -f qcow2 disk.qcow2 32G
cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd vars-install.fd
timeout 3600 qemu-system-x86_64 -machine q35,smm=on,accel=kvm -cpu host -smp 2 -m 4096 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.ms.fd \
  -drive if=pflash,format=raw,unit=1,file=vars-install.fd \
  -device virtio-scsi-pci,id=scsi0 -drive if=none,id=hd0,file=disk.qcow2,format=qcow2,discard=unmap \
  -device scsi-hd,drive=hd0,bus=scsi0.0 \
  -drive file=pve-auto.iso,media=cdrom,readonly=on \
  -boot order=d -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
  -display none -vnc 127.0.0.1:51 -serial file:install-serial.log -no-reboot
echo "qemu exited: $?"
