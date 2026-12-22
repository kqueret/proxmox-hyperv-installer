#!/bin/bash
# Replays the Windows installer's automation on the official ISO, under QEMU/KVM in Docker:
# same menu keys, same shell command, same answer disk (VHD made by the installer's -DryRun,
# or a plain FAT image). Then boots the installed system.
#
#   tests/qemu/install.sh <proxmox-ve.iso> <answer.vhd|answer.img>
#   -> VM installed, booted, SSH on 127.0.0.1:12224 (key from the DryRun folder), UI https://127.0.0.1:18007
#
# Needs Docker and /dev/kvm. Work files: tests/qemu/work/. Screenshots: work/s*.png (needs ImageMagick).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ISO=$(realpath "${1:?usage: install.sh <iso> <answer disk>}")
ANS=$(realpath "${2:?usage: install.sh <iso> <answer disk>}")
WORK="$HERE/work"; NAME=pvehv-qemu-test; IMG=pvehv-qemu
CMD="proxmox-fetch-answer partition proxmox-ais >/run/automatic-installer-answers"
case "$ANS" in *.vhd) FMT=vpc ;; *) FMT=raw ;; esac

mkdir -p "$WORK"; cp "$ANS" "$WORK/answer.$FMT"
docker image inspect $IMG >/dev/null 2>&1 || docker build -q -t $IMG "$HERE" >/dev/null
run() { docker rm -f $NAME >/dev/null 2>&1 || true
        docker run -d --name $NAME --network host --device /dev/kvm -v "$WORK":/work -v "$HERE":/t:ro \
          -v "$(dirname "$ISO")":/iso:ro $IMG bash /t/vm.sh "$@" >/dev/null; }
mon() { docker exec $NAME bash -c "echo '$1' | socat - UNIX-CONNECT:/work/mon.sock >/dev/null"; }
shot() { mon "screendump /work/$1.ppm"; sleep 1; command -v convert >/dev/null && convert "$WORK/$1.ppm" "$WORK/$1.png" || true; }

echo "== install: $(basename "$ISO") + $(basename "$ANS") ($FMT)"
run install "/iso/$(basename "$ISO")" "/work/answer.$FMT" "$FMT"
sleep 20                                   # GRUB menu (no timeout on the stock ISO)
mon "sendkey end"; sleep 0.5; mon "sendkey ret"; sleep 1.5                 # Advanced Options
mon "sendkey end"; sleep 0.5; for i in 1 2 3; do mon "sendkey up"; sleep 0.3; done
shot s1-menu; mon "sendkey ret"                                            # Install Proxmox VE (Automated)
sleep 80                                   # debug shell
python3 "$HERE/typekeys.py" "$CMD"$'\nexit\n' | while read -r l; do mon "$l"; sleep 0.05; done
sleep 20; shot s2-shell
echo "== waiting for the installer to power off (max 30 min)"
for i in $(seq 1 360); do [ "$(docker inspect -f '{{.State.Running}}' $NAME)" = false ] && break; sleep 5; done
[ "$(docker inspect -f '{{.State.Running}}' $NAME)" = false ] || { shot s3-timeout; echo "install did not finish" >&2; exit 1; }
echo "== installed ($(du -h "$WORK/disk.qcow2" | cut -f1)), booting"
run boot
for i in $(seq 1 60); do curl -sk -o /dev/null https://127.0.0.1:18007/ && break; sleep 5; done
echo "UI: $(curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:18007/)  https://127.0.0.1:18007  ssh: root@127.0.0.1 -p 12224"
echo "stop: docker rm -f $NAME"
