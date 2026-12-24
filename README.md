# Proxmox VE Hyper-V installer

Install **Proxmox VE** in a Hyper-V virtual machine on Windows, from the **official ISO**, with one executable.

![Installer wizard](docs/wizard-welcome.png)

1. Downloads the ISO from `enterprise.proxmox.com/iso/` and checks its SHA256.
2. Asks the questions of the Proxmox installer: license, disk and filesystem, country, time zone, keyboard, root password, email, network.
3. Creates the Hyper-V VM: Generation 2, Secure Boot (*Microsoft UEFI CA* template), nested virtualization, dynamic VHDX.
4. Runs the official installer **unattended**. The ISO is not modified.
5. Configures Proxmox for Hyper-V: integration services (`hyperv-daemons`), vmbr0 on DHCP, vmbr1 NAT bridge for guests, *no-subscription* repositories, upgrade. See [What the configuration changes](#what-the-configuration-changes).
6. Shows the web UI address: `https://<hostname>.mshome.net:8006`, for example `https://proxmox.mshome.net:8006` with the default name.

**Native mode** creates the VM and boots it on the ISO: the official installer opens in the Hyper-V console and you drive it yourself. When the install is done, the wizard asks for the root password once and applies the same Hyper-V configuration as the automatic mode. You can also skip that step and run `-Configure` later.

Tested on Windows 11 Pro with the *Default Switch*:
- automatic mode: a complete unattended install takes **7 minutes**;
- native mode: about 8 minutes, including the manual install in the console and the configuration that follows.

## Install

Requirements: Windows 10/11 Pro, Enterprise or Education, with the Hyper-V role enabled:

```powershell
# elevated PowerShell, then restart Windows
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
```

Download `Install-Proxmox-<version>.exe` from the **Releases** page and run it. Windows asks for administrator rights, then the wizard opens.

- The executable is not signed: SmartScreen may show "Windows protected your PC". Click *More info*, then *Run anyway*.
- The `ProxmoxHV-Installer-<version>.zip` archive holds the same scripts in plain text, for those who want to read them or run them without the executable (`Install-Proxmox.cmd`).
- Give the VM at least **32 GB** of disk. Below that, there is no `local-lvm` storage left for guests.

Log in to the web UI as `root` with the chosen password, realm *Linux PAM*. The certificate is self-signed.

| | |
|---|---|
| ![VM settings](docs/wizard-vm.png) | ![Summary](docs/wizard-summary.png) |
| ![Installation](docs/wizard-install.png) | |

### Command line

With an argument, the executable opens a console:

```
Install-Proxmox.exe -Configure Proxmox              configure a natively installed VM for Hyper-V (asks for the root password)
Install-Proxmox.exe -Remove Proxmox                 delete the VM, its disks and its work files
Install-Proxmox.exe -Config conf.json               wizard with pre-filled answers
Install-Proxmox.exe -Config conf.json -Unattended   no user interface
Install-Proxmox.exe -DryRun -OutDir C:\tmp\x        write answer.toml + answer.vhd only, no Hyper-V needed
```

`conf.json` uses the keys of `Get-PveDefaults` (`src/lib/Engine.ps1`), for example:
`{"Mode":"auto","EulaAccepted":true,"RootPassword":"...","DiskGB":64,"MemoryGB":8,"Keyboard":"fr"}`.

Log: `%LOCALAPPDATA%\ProxmoxHV\install-*.log`. Files extracted by the executable: `%LOCALAPPDATA%\ProxmoxHV\app\`.

## How it works

The automation only uses the official ISO. It does not rebuild it: the Proxmox tool for that (`proxmox-auto-install-assistant`) only runs on Linux.

- When the ISO has no `auto-installer-mode.toml`, its GRUB menu still offers *Advanced Options > Install Proxmox VE (Automated)*. That entry opens a shell that waits for `proxmox-fetch-answer <mode> >/run/automatic-installer-answers`.
- The installer writes a small 16 MB fixed VHD (MBR + FAT16, label `PROXMOX-AIS`) holding `answer.toml`, in plain .NET (`src/lib/AnswerDisk.ps1`), and attaches it on SCSI LUN 1.
- It types the menu keys and the command on the VM keyboard through `Msvm_Keyboard` (Hyper-V WMI):
  - `TypeKey` for the menu;
  - `TypeScancodes` with a US layout table for the text. `TypeText` translates through the *host* keyboard layout: on an AZERTY host the command reaches the VM as garbage.
- Disk activity on the VHDX confirms the install has started (up to 4 attempts). The answer file sets `reboot-mode = "power-off"`, so the VM turning off marks the end of the install.
- The answer disk, which holds the root password, and the ISO are then removed.
- `answer.toml` adds an SSH key generated on Windows. The post-install step runs over `scp.exe`/`ssh.exe` (`src/guest/postinstall.sh`).
- Native mode: the root password reaches `ssh.exe` through `SSH_ASKPASS`, from an environment variable read by a small helper. It is never written to disk nor shown on a command line, and it is only used to install the installer's SSH key.
- Finding the VM address: Hyper-V KVP, then ARP by MAC address, a ping sweep of the vEthernet subnet, and finally the `*.mshome.net` DNS name.

## What the configuration changes

After the install, `src/guest/postinstall.sh` runs once inside Proxmox over SSH, as root. It runs in automatic mode, with `-Configure`, and at the end of native mode. Every step is printed in the log as `PVEHV-STEP:`.

| Step | Change |
|---|---|
| Repositories | `pve-enterprise` is disabled: it answers 401 without a subscription. `pve-no-subscription` is added. Ceph switches to its no-subscription component. |
| Packages | `apt-get update`, then `full-upgrade`, which keeps existing configuration files. |
| Hyper-V integration | `hyperv-daemons`: KVP (Hyper-V sees the VM address), VSS, file copy. |
| Boot | The Hyper-V drivers (`hv_vmbus`, `hv_storvsc`, `hv_netvsc`, `hv_utils`) go into the initramfs. A signed copy of GRUB is placed at `\EFI\BOOT\BOOTX64.EFI`, so the VM still boots if its UEFI boot entries are lost. |
| Network | Only on the Default Switch: the `vmbr0` stanza goes from the static address frozen by the installer to DHCP, in place. Other interfaces, bridges and VLANs are kept. A `pve-hv-hosts` service updates `/etc/hosts` with the current address at each boot. On any other switch, a static address is kept. |
| Guest NAT bridge | `vmbr1`, `10.111.0.1/24`, with forwarding and masquerading through `vmbr0`, added if missing. Guests use static addresses in `10.111.0.0/24`. |

The original network file is saved as `/etc/network/interfaces.pvehv-orig`. The script is safe to run twice. The VM reboots afterwards.

## Development

```
src/                    the installer (embedded as is in the executable)
  ProxmoxInstaller.ps1  WinForms wizard + -Configure/-Remove/-DryRun/-Unattended/-Render modes
  lib/Engine.ps1        ISO, answer.toml, Hyper-V VM, keyboard, SSH, post-install
  lib/AnswerDisk.ps1    fixed FAT16 VHD in plain .NET
  guest/                scripts run inside Proxmox after the install
launcher/               C# launcher: extracts src/, runs PowerShell, requireAdministrator manifest
build.ps1               builds dist\Install-Proxmox-<v>.exe + the zip (csc.exe from the .NET Framework, no SDK)
package.sh              the same, from WSL
tests/qemu/             test bench: official ISO + answer disk + simulated keyboard, under QEMU/KVM
tests/api-test.sh       creates containers and VMs through the API of an installed Proxmox
```

Build a release:

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1 -Version 1.2.3      # Windows
./package.sh 1.2.3                                                     # or from WSL
```

The screenshots in `docs/` come from `ProxmoxInstaller.ps1 -Render <folder>`, which saves every page of the wizard as a PNG, with no Hyper-V or administrator rights needed.

To test a new ISO without Hyper-V, see [tests/qemu/README.md](tests/qemu/README.md).

Two earlier approaches are kept in the `archive/multi-approaches` tag: a prebuilt VHDX image built on Linux, and Proxmox VE as a WSL 2 distribution (a proof of concept, since a WSL distribution cannot be isolated from the others).

## Known limitations

- Native mode: the official installer turns the DHCP lease into a static address, which stops working when the Default Switch changes subnet on a Windows restart. The configuration step, offered at the end of the native install or run with `-Configure`, switches it back to DHCP. If you skip it, the address and the `*.mshome.net` name stay stale.
- Keeping a static address on a switch other than the Default Switch was only tested on sample network files, not on a real Hyper-V external or internal switch.
- The wait times (25 s before the menu, 90 s before the shell) were only measured on one machine.
- `disk-list = ["sda"]` assumes the system VHDX is the first SCSI disk, which is the case in the VM the installer creates.
- The root password is stored in plain text in `answer.toml`, on a VHD deleted at the end of the install. With `-Config`, it is also in plain text in the JSON file.
- The installer depends on the *Automated* entry of the ISO's GRUB menu: it must be retested with each new Proxmox VE release.

## License

MIT, see [LICENSE](LICENSE).

This project is not affiliated with or endorsed by Proxmox Server Solutions GmbH. Proxmox VE is distributed under the AGPLv3.
