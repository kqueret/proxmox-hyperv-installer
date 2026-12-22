#!/bin/bash
# Inside pve-hv-builder: boot a COPY of the final disk as a new Hyper-V VM
# would: empty UEFI NVRAM (fallback \EFI\BOOT\BOOTX64.EFI), Secure Boot with
# Microsoft keys, a different NIC model (e1000 -> must still become nic0).
# Exposes UI on 127.0.0.1:18006, monitor on build/test-monitor.sock.
set -eu
cd /w/build
qemu-img create -q -f qcow2 -F vhdx -b ../out/proxmox-hyperv.vhdx test-overlay.qcow2
cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd vars-test.fd
exec qemu-system-x86_64 -machine q35,smm=on,accel=kvm -cpu host -smp 4 -m 6144 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.ms.fd \
  -drive if=pflash,format=raw,unit=1,file=vars-test.fd \
  -device virtio-scsi-pci,id=scsi0 -drive if=none,id=hd0,file=test-overlay.qcow2,format=qcow2 \
  -device scsi-hd,drive=hd0,bus=scsi0.0 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:18006-:8006,hostfwd=tcp:127.0.0.1:12223-:22 -device e1000,netdev=n0 \
  -display none -monitor unix:test-monitor.sock,server,nowait -serial file:test-serial.log
