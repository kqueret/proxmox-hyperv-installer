#!/bin/bash
# Inside pve-hv-builder: stock official ISO + answer disk, VM layout like Hyper-V Gen2
# (target disk LUN0, answer disk LUN1, DVD). Monitor: build/native/mon.sock
set -eu
cd /w/build/native
AIS=${1:-ais.img}; AISFMT=${2:-raw}
rm -f disk.qcow2; qemu-img create -q -f qcow2 disk.qcow2 32G
cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd vars.fd
exec qemu-system-x86_64 -machine q35,smm=on,accel=kvm -cpu host -smp 2 -m 4096 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.ms.fd \
  -drive if=pflash,format=raw,unit=1,file=vars.fd \
  -device virtio-scsi-pci,id=scsi0 \
  -drive if=none,id=hd0,file=disk.qcow2,format=qcow2,discard=unmap -device scsi-hd,drive=hd0,bus=scsi0.0,lun=0 \
  -drive if=none,id=hd1,file=$AIS,format=$AISFMT -device scsi-hd,drive=hd1,bus=scsi0.0,lun=1 \
  -drive if=none,id=cd0,file=/w/iso/proxmox-ve_9.3-1.iso,format=raw,readonly=on -device scsi-cd,drive=cd0,bus=scsi0.0,lun=2 \
  -boot order=d -netdev user,id=n0,hostfwd=tcp:127.0.0.1:12224-:22,hostfwd=tcp:127.0.0.1:18007-:8006 -device virtio-net-pci,netdev=n0 \
  -display none -monitor unix:mon.sock,server,nowait -no-reboot
