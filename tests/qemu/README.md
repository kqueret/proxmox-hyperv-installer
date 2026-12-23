# QEMU test bench

Replays the Windows installer's automation on the **official ISO**, under QEMU/KVM in Docker, without Hyper-V. The VM mirrors the Hyper-V Gen2 VM: target disk on LUN 0, answer disk on LUN 1, ISO on LUN 2, OVMF with Secure Boot. It receives the same menu keys and the same shell command. Run it with each new ISO release.

```sh
# 1. answer disk made by the installer itself (on Windows, no Hyper-V needed)
Install-Proxmox.cmd -Config conf.json -DryRun -OutDir C:\tmp\dry
# 2. install + boot
tests/qemu/install.sh tests/qemu/iso/proxmox-ve_9.3-1.iso /mnt/c/tmp/dry/answer.vhd
# 3. checks (password from conf.json)
PVE_URL=https://127.0.0.1:18007 PVE_PW=... BRIDGE=vmbr0 tests/api-test.sh
```

- `install.sh`: orchestration (Docker, keys through the QEMU monitor, wait for power-off, boot). Screenshots in `work/s*.png`.
- `vm.sh`: the VM itself (`install` or `boot`), run inside the container.
- `typekeys.py`: turns text into QEMU `sendkey` commands (US layout, like the installer console).
- `Dockerfile`: QEMU, OVMF, `proxmox-auto-install-assistant` (for `validate-answer`).

Validate an `answer.toml`:

```sh
docker run --rm -v /mnt/c/tmp/dry:/a pvehv-qemu proxmox-auto-install-assistant validate-answer /a/answer.toml
```

The post-install step (`src/guest/postinstall.sh`) can then be run from Windows against `127.0.0.1:12224`, with the `ssh\id_ed25519` key from the DryRun folder and `Invoke-PvePostInstall` (`src/lib/Engine.ps1`, `-Port` parameter).
