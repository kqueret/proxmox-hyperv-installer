#!/bin/bash
# Host side: drive the stock ISO menu + debug shell like the Windows installer will (keystrokes only).
cd "$(dirname "$0")/../.."
CMD=${1:-"proxmox-fetch-answer partition proxmox-ais >/run/automatic-installer-answers"}
M() { docker exec pve-native bash -c "echo '$1' | socat - UNIX-CONNECT:/w/build/native/mon.sock >/dev/null"; }
docker rm -f pve-native >/dev/null 2>&1; rm -f build/native/mon.sock
docker run -d --name pve-native --network host --device /dev/kvm -v $PWD:/w -w /w pve-hv-builder build/native/run-native.sh "${AIS:-ais.img}" "${AISFMT:-raw}" >/dev/null
sleep 20
M "sendkey end"; sleep 0.5; M "sendkey ret"; sleep 1.5; M "sendkey end"; sleep 0.5
for i in 1 2 3; do M "sendkey up"; sleep 0.3; done; M "sendkey ret"
sleep 80
python3 build/native/typekeys.py "$CMD"$'\nexit\n' > build/native/keys.txt
docker exec pve-native bash -c 'while read l; do echo "$l" | socat - UNIX-CONNECT:/w/build/native/mon.sock >/dev/null; sleep 0.05; done < /w/build/native/keys.txt'
sleep 30; M "screendump /w/build/native/s5.ppm"; sleep 1
convert build/native/s5.ppm /tmp/claude-1000/s/666100374597/scratchpad/n5.png
