# Proxmox VE 9 on WSL2 (Debian 13 trixie)

> **Proof of concept.** Running Proxmox as a WSL distribution works, but it
> cannot be isolated from the other distributions (see
> [Conclusions](#conclusions)). For real use, run PVE in a VM (nested KVM
> inside WSL, or Hyper-V).

Built like the official Debian WSL rootfs ([salsa.debian.org/debian/WSL](https://salsa.debian.org/debian/WSL),
`create-targz.sh`, mmdebstrap, tag v1.27.0.0) plus the Proxmox VE `pve-no-subscription`
repository. `linux_files/debian.sources`, `linux_files/profile` and `pictures/debian_logo.ico`
are copied unchanged from that repository (MIT, see its LICENSE).

```sh
sudo apt install mmdebstrap
./create-proxmox-wsl.sh            # -> out/Proxmox-VE_WSL_AMD64.wsl (~530 MB, ~3 min)
```

```powershell
wsl --install --from-file Proxmox-VE_WSL_AMD64.wsl --name Proxmox-VE
# first launch asks for the root password (web UI login: root / Linux PAM)
wsl -d Proxmox-VE --exec sleep infinity   # keep it running, WSL stops idle distros
```

Web UI: https://localhost:8006

### Stopping it — read this

**Stop the guests before stopping the distribution**, otherwise the whole WSL
VM (every distribution) may go down:

```sh
# inside the distro
pct list; qm list                 # see what runs
pct stop <ctid>; qm stop <vmid>   # or: qm shutdown / pct shutdown
systemctl poweroff                # then stop PVE itself
```

Only after that: `wsl --terminate`, `wsl --unregister` or `wsl --shutdown`.

## What differs from a regular PVE install

All WSL2 distributions share one kernel and **one network namespace**. The image
is built so that Proxmox never touches what belongs to the other distros:

| Item | Choice | Why |
|---|---|---|
| Kernel, firmware, grub | not installed, apt-pinned to -1 | WSL provides the kernel |
| `lo` | `address-purge no` | ifupdown2 would remove WSL's DNS address 10.255.255.254 |
| `eth0` | never declared | owned by WSL |
| `vmbr0` | 10.111.0.1/24, no ports, NAT (iptables-nft MASQUERADE) | guests network |
| `pve-firewall` | masked | no ebtables in WSL kernel; switches iptables to legacy |
| sysctl `10-pve.conf` | overridden | `bridge-nf-call-iptables=0` would break Docker in other distros |
| ssh, rpcbind | masked | would listen on :22 / :111 for the whole WSL VM |
| postfix | local only, no smtpd | :25 often already used |
| lxcfs | `ConditionVirtualization=` cleared | systemd detects WSL as a container |
| `/etc/hosts` | regenerated each boot (`pve-wsl-init`) | node name must resolve to the current WSL IP |
| node certs, storage.cfg | created at first boot (`pve-wsl-firstboot`) | pmxcfs is not running in the build chroot |
| maintainer scripts | run under `unshare --net` | ifupdown2's postinst runs `ifreload -a` on the build host otherwise |

Storage: one `dir` storage `local` (/var/lib/vz) with all content types; CT
disks are raw images loop-mounted.

## Tested (WSL 3.0.5, kernel 6.18.58.1)

- `wsl --install --from-file` + OOBE, clean cold boot (`systemctl is-system-running` = running)
- Web UI from WSL and from Windows, login root@pam
- Template download + unprivileged Debian 13 CT (NAT internet, apt)
- OCI image pull (docker.io/library/alpine) + CT from OCI image
- ISO download from URL + KVM VM (nested KVM) booting the ISO
- noVNC (VM) and xterm.js (CT) consoles in a browser
- Host side unchanged except vmbr0, its route and the MASQUERADE rule

## Limits

- Single node only (no corosync/cluster, no ssh).
- No PVE firewall, no ZFS/LVM/Ceph storage (no kernel modules / disks).
- Only one PVE distro can run at a time (port 8006 is shared).
- The WSL IP changes on every WSL restart (NAT mode); `/etc/hosts` follows.

## Conclusions

What the POC shows:

- A `.wsl` image built from the official Debian WSL source, installable with
  one command, with a working web UI.
- LXC containers (Proxmox templates and OCI images), ISO download and KVM VMs
  work, and so do the noVNC and xterm.js consoles.
- In normal operation the other distributions (Docker in particular) are not
  disturbed.

What it also shows:

- **No isolation, by design.** WSL2 distributions are namespaces on one
  kernel and one network stack. A hypervisor has to drive the kernel (loop
  devices, KVM, FUSE, modules, sysctl) and the network (bridges, NAT), so
  Proxmox necessarily acts on parts shared with every distribution.
- **An abrupt stop is dangerous.** Twice during the tests,
  `wsl --terminate` / `wsl --unregister` on a PVE distribution that still had
  running containers and a VM restarted the whole WSL VM: the other
  distributions' sessions were cut and Nexus stopped. Probable cause, not
  proven (no crash dump): kernel objects (loop devices on the distribution's
  disk, KVM, FUSE mounts) killed without a clean teardown.
- **Fragile.** Coexistence relies on many overrides (firewall, ssh, rpcbind,
  sysctl, `lo`, postfix). A PVE update may bring the defaults back: after
  `apt full-upgrade`, check `/usr/lib/sysctl.d/`, masked units and
  `/etc/network/interfaces`.

Rules while using it:

1. Always stop the guests before stopping the distribution (see above).
2. Run only one PVE distribution at a time (port 8006 is shared).
3. Keep guests small: they take RAM and CPU from the budget shared by all the
   distributions (`.wslconfig`).
