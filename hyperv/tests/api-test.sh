#!/bin/bash
# End-to-end test through the PVE REST API (what the web UI does):
# template CT, OCI image CT, ISO download, KVM VM.
# usage: PVE_URL=https://host:8006 PVE_PW=... PVE_NODE=proxmox BRIDGE=vmbr1 tests/api-test.sh
set -u
B=${PVE_URL:-https://127.0.0.1:8006}/api2/json; N=${PVE_NODE:-proxmox}; BR=${BRIDGE:-vmbr1}
R=$(curl -sk --data-urlencode username=root@pam --data-urlencode "password=$PVE_PW" $B/access/ticket)
T=$(echo "$R" | python3 -c 'import sys,json;print(json.load(sys.stdin)["data"]["ticket"])') || { echo "LOGIN FAILED: $R"; exit 1; }
C=$(echo "$R" | python3 -c 'import sys,json;print(json.load(sys.stdin)["data"]["CSRFPreventionToken"])')
echo "login OK"
api() { m=$1; p=$2; shift 2; curl -sk -X $m -b "PVEAuthCookie=$T" -H "CSRFPreventionToken: $C" "$@" "$B$p"; }
upid() { python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("data") or ("ERR:"+json.dumps(d)))'; }
wait_task() {
  case "$1" in ERR:*) echo "  FAILED to start: $1"; return;; esac
  for i in $(seq 1 200); do
    s=$(api GET "/nodes/$N/tasks/$1/status" | python3 -c 'import sys,json;d=json.load(sys.stdin)["data"];print(d["status"], d.get("exitstatus",""))')
    [ "${s%% *}" = stopped ] && { echo "  task: $s"; [ "$s" = "stopped OK" ] || api GET "/nodes/$N/tasks/$1/log?limit=500" | python3 -c 'import sys,json;[print("   |",l["t"]) for l in json.load(sys.stdin)["data"][-8:]]'; return; }
    sleep 3
  done; echo "  task timeout"; }
TPL=$(api GET /nodes/$N/aplinfo | python3 -c 'import sys,json;print(sorted(t["template"] for t in json.load(sys.stdin)["data"] if t["template"].startswith("debian-13-standard") and "amd64" in t["template"])[-1])')
echo "1. template $TPL";   wait_task "$(api POST /nodes/$N/aplinfo --data-urlencode storage=local --data-urlencode template=$TPL | upid)"
echo "2. CT 100 create";   wait_task "$(api POST /nodes/$N/lxc --data-urlencode vmid=100 --data-urlencode ostemplate=local:vztmpl/$TPL --data-urlencode hostname=ct-test --data-urlencode memory=512 --data-urlencode rootfs=local-lvm:4 --data-urlencode net0=name=eth0,bridge=$BR,ip=10.111.0.100/24,gw=10.111.0.1 --data-urlencode unprivileged=1 --data-urlencode features=nesting=1 --data-urlencode password=CtTest-2026 --data-urlencode nameserver=1.1.1.1 | upid)"
echo "3. CT 100 start";    wait_task "$(api POST /nodes/$N/lxc/100/status/start | upid)"
echo "4. OCI pull alpine"; wait_task "$(api POST /nodes/$N/storage/local/oci-registry-pull --data-urlencode reference=docker.io/library/alpine:latest | upid)"
echo "5. CT 101 from OCI"; wait_task "$(api POST /nodes/$N/lxc --data-urlencode vmid=101 --data-urlencode ostemplate=local:vztmpl/alpine_latest.tar --data-urlencode hostname=oci-alpine --data-urlencode memory=256 --data-urlencode rootfs=local-lvm:1 --data-urlencode net0=name=eth0,bridge=$BR,ip=10.111.0.101/24,gw=10.111.0.1 --data-urlencode unprivileged=1 | upid)"
echo "   CT 101 start";    wait_task "$(api POST /nodes/$N/lxc/101/status/start | upid)"
echo "6. ISO download";    wait_task "$(api POST /nodes/$N/storage/local/download-url --data-urlencode content=iso --data-urlencode filename=alpine-virt.iso --data-urlencode url=https://dl-cdn.alpinelinux.org/alpine/v3.23/releases/x86_64/alpine-virt-3.23.0-x86_64.iso | upid)"
echo "7. VM 200 create";   wait_task "$(api POST /nodes/$N/qemu --data-urlencode vmid=200 --data-urlencode name=vm-alpine --data-urlencode memory=512 --data-urlencode net0=virtio,bridge=$BR --data-urlencode scsi0=local-lvm:2 --data-urlencode ide2=local:iso/alpine-virt.iso,media=cdrom --data-urlencode boot='order=ide2;scsi0' --data-urlencode ostype=l26 | upid)"
echo "8. VM 200 start";    wait_task "$(api POST /nodes/$N/qemu/200/status/start | upid)"
echo "== resources"; api GET "/cluster/resources?type=vm" | python3 -c 'import sys,json;[print(" ",r["id"],r["name"],r["status"]) for r in json.load(sys.stdin)["data"]]'
