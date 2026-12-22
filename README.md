# Proxmox VE pour Hyper-V : installeur Windows

Installe **Proxmox VE** dans une machine virtuelle Hyper-V, à partir de l'**ISO officielle**, en un seul exécutable.

1. Télécharge l'ISO depuis `enterprise.proxmox.com/iso/` et vérifie son SHA256.
2. Pose les questions de l'installeur Proxmox : licence, disque et système de fichiers, pays, fuseau, clavier, mot de passe root, e-mail, réseau.
3. Crée la VM Hyper-V : génération 2, Secure Boot (modèle *Microsoft UEFI CA*), virtualisation imbriquée, VHDX dynamique.
4. Lance l'installeur officiel **sans intervention**. L'ISO n'est pas modifiée.
5. Configure Proxmox pour Hyper-V : services d'intégration (`hyperv-daemons`), vmbr0 en DHCP, vmbr1 en NAT pour les invités, dépôt *no-subscription*, mise à jour.
6. Donne l'adresse de l'interface web : `https://proxmox.mshome.net:8006`.

Le **mode natif** crée seulement la VM et la démarre sur l'ISO : l'installeur officiel s'ouvre dans la console Hyper-V et on l'utilise soi-même.

Testé sur Windows 11 Pro avec le *Default Switch* : installation automatique complète en **7 minutes**.

## Installation

Prérequis : Windows 10/11 Pro, Entreprise ou Éducation, avec le rôle Hyper-V activé :

```powershell
# PowerShell administrateur, puis redémarrer Windows
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
```

Télécharger `Install-Proxmox-<version>.exe` depuis la page **Releases** et le lancer. Windows demande les droits administrateur, puis l'assistant s'ouvre.

- L'exe n'est pas signé : SmartScreen peut afficher « Windows a protégé votre ordinateur ». Cliquer sur *Informations complémentaires*, puis *Exécuter quand même*.
- Le zip `ProxmoxHV-Installer-<version>.zip` contient les mêmes scripts, en clair, pour qui veut les lire ou les lancer sans l'exe (`Install-Proxmox.cmd`).
- Prévoir au moins **32 Go** de disque pour la VM. En dessous, il n'y a pas de stockage `local-lvm` pour les invités.

Connexion à l'interface web : `root` + le mot de passe choisi, realm *Linux PAM*. Le certificat est auto-signé.

### Options en ligne de commande

Avec un argument, l'exe ouvre une console :

```
Install-Proxmox.exe -Remove Proxmox                 supprime la VM, ses disques et ses fichiers de travail
Install-Proxmox.exe -Config conf.json               assistant pré-rempli
Install-Proxmox.exe -Config conf.json -Unattended   sans interface
Install-Proxmox.exe -DryRun -OutDir C:\tmp\x        génère answer.toml + answer.vhd, sans Hyper-V
```

`conf.json` reprend les clés de `Get-PveDefaults` (`src/lib/Engine.ps1`), par exemple :
`{"Mode":"auto","EulaAccepted":true,"RootPassword":"...","DiskGB":64,"MemoryGB":8,"Keyboard":"fr"}`.

Journal : `%LOCALAPPDATA%\ProxmoxHV\install-*.log`. Fichiers extraits par l'exe : `%LOCALAPPDATA%\ProxmoxHV\app\`.

## Fonctionnement

L'automatisation n'utilise que l'ISO officielle, sans la reconstruire (`proxmox-auto-install-assistant` est un outil Linux).

- Quand l'ISO ne contient pas de `auto-installer-mode.toml`, son menu GRUB propose quand même *Advanced Options > Install Proxmox VE (Automated)*. Cette entrée ouvre un shell qui attend `proxmox-fetch-answer <mode> >/run/automatic-installer-answers`.
- L'installeur crée un petit VHD fixe de 16 Mo (MBR + FAT16, étiquette `PROXMOX-AIS`) qui contient `answer.toml`. Il est écrit en .NET pur (`src/lib/AnswerDisk.ps1`) et attaché en SCSI LUN1.
- Le menu et la commande sont tapés au clavier de la VM par `Msvm_Keyboard` (WMI Hyper-V) :
  - `TypeKey` pour le menu ;
  - `TypeScancodes` en disposition US pour le texte. `TypeText` traduit selon la disposition de l'hôte : sur un poste AZERTY, la commande arrive illisible.
- L'activité du VHDX confirme que l'installation a démarré (jusqu'à 4 essais). Comme `reboot-mode = "power-off"`, l'extinction de la VM marque la fin de l'installation.
- Le disque de réponses, qui contient le mot de passe, et l'ISO sont ensuite retirés.
- `answer.toml` ajoute une clé SSH générée sous Windows. La post-installation passe par `scp.exe`/`ssh.exe` (`src/guest/postinstall.sh`).
- Recherche de l'IP : KVP Hyper-V, puis ARP par adresse MAC, balayage du sous-réseau du vEthernet, enfin DNS `*.mshome.net`.

## Développement

```
src/                    l'installeur (embarqué tel quel dans l'exe)
  ProxmoxInstaller.ps1  assistant WinForms + modes -DryRun/-Unattended/-Remove/-Render
  lib/Engine.ps1        ISO, answer.toml, VM Hyper-V, clavier, SSH, post-installation
  lib/AnswerDisk.ps1    VHD fixe FAT16 en .NET pur
  guest/                scripts exécutés dans Proxmox après l'installation
launcher/               lanceur C# : extrait src/ puis lance PowerShell, manifeste requireAdministrator
build.ps1               construit dist\Install-Proxmox-<v>.exe + le zip (csc.exe du .NET Framework, aucun SDK)
package.sh              même chose depuis WSL
tests/qemu/             banc de test : ISO officielle + disque de réponses + clavier simulé, sous QEMU/KVM
tests/api-test.sh       création de CT/VM par l'API d'un Proxmox installé
```

Construire une release :

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1 -Version 0.1.0      # Windows
./package.sh 0.1.0                                                     # ou depuis WSL
```

Tester une nouvelle ISO sans Hyper-V : voir [tests/qemu/README.md](tests/qemu/README.md).

## Limites connues

- Le mode natif n'a pas encore été exécuté de bout en bout.
- Les délais d'attente (25 s avant le menu, 90 s avant le shell) n'ont été mesurés que sur une seule machine.
- `disk-list = ["sda"]` suppose que le VHDX système est le premier disque SCSI. C'est le cas dans la VM créée.
- Le mot de passe root transite en clair dans `answer.toml`, sur un VHD supprimé en fin d'installation. Avec `-Config`, il est aussi en clair dans le JSON.
- L'installeur dépend de l'entrée *Automated* du menu GRUB de l'ISO : il faut le retester à chaque nouvelle version de Proxmox VE.

Les approches abandonnées (image VHDX préconstruite, Proxmox comme distribution WSL) sont conservées dans le tag `archive/multi-approches`.

Ce projet n'est ni affilié à Proxmox Server Solutions GmbH, ni soutenu par elle. Proxmox VE est distribué sous licence AGPLv3.
