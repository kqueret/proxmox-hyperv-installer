# Proxmox VE sur Windows

Trois façons de faire tourner Proxmox VE 9 (Debian 13 trixie) sur un poste Windows, testées sur Windows 11 Pro.

| Dossier | Approche | Statut |
|---|---|---|
| [`hyperv/installer/`](hyperv/installer/README.md) | **Installeur Windows** : télécharge l'ISO officielle, crée une VM Hyper-V et pilote l'installeur Proxmox (mode automatique), ou démarre simplement sur l'ISO (mode natif) | **Recommandé.** Testé de bout en bout sur Hyper-V (7 min) |
| [`hyperv/`](hyperv/README.md) | Image VHDX préconstruite sous Linux (`build.sh`) + outil `pvehv` pour la gérer « à la WSL » | Testé sous QEMU, pas encore sur Hyper-V |
| [`wsl/`](wsl/README.md) | Proxmox VE comme distribution WSL2 | Preuve de concept : pas d'isolation vis-à-vis des autres distributions |

## Télécharger l'installeur

Page **Releases** du dépôt : `ProxmoxHV-Installer-<version>.zip`. Décompresser, puis lancer `Install-Proxmox.exe`.

Prérequis : Windows 10/11 Pro, Entreprise ou Éducation, avec le rôle Hyper-V activé :

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All   # PowerShell administrateur, puis redémarrer
```

## Construire une release

```sh
# sous Windows (ou depuis WSL via cmd.exe) : compile le lanceur sans console
hyperv\installer\launcher\build-launcher.cmd
# puis
hyperv/installer/package.sh 0.1.0      # -> hyperv/installer/dist/ProxmoxHV-Installer-0.1.0.zip
```

## Avertissement

Ce projet n'est ni affilié à Proxmox Server Solutions GmbH, ni soutenu par elle. Il automatise l'installeur officiel sans le modifier. Proxmox VE est distribué sous licence AGPLv3.
