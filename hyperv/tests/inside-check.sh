echo "== services"; systemctl is-system-running; systemctl --failed --no-legend
systemctl is-active ssh pve-hv-hosts pve-hv-firstboot hv-kvp-daemon pveproxy | tr '\n' ' '; echo
echo "== net"; ip -br l | grep -E "nic0|vmbr"; ip -br a show vmbr0; grep proxmox /etc/hosts
echo "== secure boot"; mokutil --sb-state 2>/dev/null || echo "SecureBoot var byte: $(od -An -tx1 /sys/firmware/efi/efivars/SecureBoot-* | awk '{print $NF}')"
efibootmgr | head -6
echo "== uniqueness"; cat /etc/machine-id; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub; openssl x509 -in /etc/pve/pve-root-ca.pem -noout -startdate -subject
echo "== initramfs hv drivers"; lsinitramfs /boot/initrd.img-$(uname -r) | grep -oE "hv_(vmbus|storvsc|netvsc|utils)\.ko" | sort -u | tr '\n' ' '; echo
echo "== kvp pool 1"; python3 -c "
d=open('/var/lib/hyperv/.kvp_pool_1','rb').read()
for i in range(0,len(d),2560): print(d[i:i+512].rstrip(b'\0').decode(), '=', d[i+512:i+2560].rstrip(b'\0').decode()[:4]+'...')"
uname -r; pveversion; df -h / | tail -1; pvesm status
