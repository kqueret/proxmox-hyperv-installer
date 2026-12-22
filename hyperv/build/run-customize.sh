#!/bin/bash
# Inside pve-hv-builder: boot the installed disk, copy guest/ over SSH, run
# customize.sh (which seals and powers off).
set -eu
cd /w/build
PORT=${1:-12222}
PW=$(sed -n 's/^root-password = "\(.*\)"/\1/p' answer.toml)
qemu-system-x86_64 -machine q35,smm=on,accel=kvm -cpu host -smp 2 -m 4096 \
  -global driver=cfi.pflash01,property=secure,value=on \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.ms.fd \
  -drive if=pflash,format=raw,unit=1,file=vars-install.fd \
  -device virtio-scsi-pci,id=scsi0 -drive if=none,id=hd0,file=disk.qcow2,format=qcow2,discard=unmap \
  -device scsi-hd,drive=hd0,bus=scsi0.0 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:${PORT}-:22 -device virtio-net-pci,netdev=n0 \
  -display none -serial file:customize-serial.log -pidfile /w/build/qemu.pid -daemonize
SSH="sshpass -p $PW ssh -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR root@127.0.0.1"
for i in $(seq 1 120); do $SSH true 2>/dev/null && break; sleep 5; done
$SSH 'pveversion; uptime'
tar -C /w -cf - guest | $SSH 'rm -rf /root/pve-hv && mkdir /root/pve-hv && tar -C /root/pve-hv --strip-components=1 -xf -'
$SSH 'bash /root/pve-hv/customize.sh' > customize.log 2>&1 || true
# customize.sh ends with poweroff: wait for QEMU to exit.
for i in $(seq 1 120); do kill -0 "$(cat /w/build/qemu.pid)" 2>/dev/null || break; sleep 2; done
kill -0 "$(cat /w/build/qemu.pid)" 2>/dev/null && { echo "VM did not power off"; exit 1; }
tail -n 20 customize.log
