#!/bin/bash
# Boot the installed disk (ISO and answer disk removed), same NVRAM as the install.
set -eu
cd /w/build/native
exec qemu-system-x86_64 -machine q35,smm=on,accel=kvm -cpu host -smp 4 -m 4096 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.ms.fd \
  -drive if=pflash,format=raw,unit=1,file=vars.fd \
  -device virtio-scsi-pci,id=scsi0 \
  -drive if=none,id=hd0,file=disk.qcow2,format=qcow2,discard=unmap -device scsi-hd,drive=hd0,bus=scsi0.0,lun=0 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:12224-:22,hostfwd=tcp:127.0.0.1:18007-:8006 -device virtio-net-pci,netdev=n0 \
  -display none -monitor unix:mon.sock,server,nowait
