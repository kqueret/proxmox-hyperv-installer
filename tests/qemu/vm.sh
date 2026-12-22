#!/bin/bash
# Runs inside the test container (image pvehv-qemu). Layout like the Hyper-V Gen2 VM:
# target disk on SCSI LUN0, answer disk LUN1, ISO on LUN2, OVMF with Secure Boot.
#   vm.sh install <iso> <answer-disk> <format raw|vpc>   (powers off at the end of the install)
#   vm.sh boot                                            (installed disk only; ssh :12224, UI :18007)
set -eu
cd /work
OVMF="-global driver=cfi.pflash01,property=secure,value=on
 -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.ms.fd
 -drive if=pflash,format=raw,unit=1,file=vars.fd"
NET="-netdev user,id=n0,hostfwd=tcp:127.0.0.1:12224-:22,hostfwd=tcp:127.0.0.1:18007-:8006 -device virtio-net-pci,netdev=n0"
COMMON="-machine q35,smm=on,accel=kvm -cpu host -smp 4 -m 4096 -device virtio-scsi-pci,id=scsi0
 -drive if=none,id=hd0,file=disk.qcow2,format=qcow2,discard=unmap -device scsi-hd,drive=hd0,bus=scsi0.0,lun=0
 -display none -monitor unix:mon.sock,server,nowait"
case "$1" in
install)
    rm -f disk.qcow2 mon.sock; qemu-img create -q -f qcow2 disk.qcow2 128G   # sparse; must be >= hdsize of the answer
    cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd vars.fd
    # shellcheck disable=SC2086
    exec qemu-system-x86_64 $COMMON $OVMF $NET -no-reboot -boot order=d \
      -drive if=none,id=hd1,file="$3",format="$4" -device scsi-hd,drive=hd1,bus=scsi0.0,lun=1 \
      -drive if=none,id=cd0,file="$2",format=raw,readonly=on -device scsi-cd,drive=cd0,bus=scsi0.0,lun=2 ;;
boot)
    rm -f mon.sock
    # shellcheck disable=SC2086
    exec qemu-system-x86_64 $COMMON $OVMF $NET ;;
esac
