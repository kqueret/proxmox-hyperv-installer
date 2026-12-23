# Banc de test QEMU

Rejoue l'automatisation de l'installeur Windows sur l'**ISO officielle**, sous QEMU/KVM dans Docker, sans Hyper-V. La VM imite la VM Hyper-V Gen2 : disque cible en LUN0, disque de réponses en LUN1, ISO en LUN2, OVMF avec Secure Boot. On y envoie les mêmes touches de menu et la même commande dans le shell. À lancer à chaque nouvelle version de l'ISO.

```sh
# 1. disque de réponses généré par l'installeur lui-même (sous Windows, sans Hyper-V)
Install-Proxmox.cmd -Config conf.json -DryRun -OutDir C:\tmp\dry
# 2. installation + démarrage
tests/qemu/install.sh tests/qemu/iso/proxmox-ve_9.3-1.iso /mnt/c/tmp/dry/answer.vhd
# 3. vérifications (mot de passe de conf.json)
PVE_URL=https://127.0.0.1:18007 PVE_PW=... BRIDGE=vmbr0 tests/api-test.sh
```

- `install.sh` : orchestration (Docker, touches via le moniteur QEMU, attente de l'extinction, redémarrage). Captures d'écran dans `work/s*.png`.
- `vm.sh` : la VM elle-même (`install` ou `boot`), exécutée dans le conteneur.
- `typekeys.py` : convertit le texte en `sendkey` QEMU (disposition US, comme la console de l'installeur).
- `Dockerfile` : QEMU, OVMF, `proxmox-auto-install-assistant` (pour `validate-answer`).

Valider un `answer.toml` :

```sh
docker run --rm -v /mnt/c/tmp/dry:/a pvehv-qemu proxmox-auto-install-assistant validate-answer /a/answer.toml
```

La post-installation (`src/guest/postinstall.sh`) peut ensuite être lancée depuis Windows contre `127.0.0.1:12224`, avec la clé `ssh\id_ed25519` du dossier DryRun et `Invoke-PvePostInstall` (`src/lib/Engine.ps1`, paramètre `-Port`).
