# Proxmox VE dans Hyper-V, « à la façon WSL »

Image disque Proxmox VE 9.3 prête à démarrer (VHDX) + un outil `pvehv` qui
la gère comme `wsl.exe` gère une distro : `pvehv install`, `start`, `stop`,
`status`, `ui`, `password`, `console`, `uninstall`.

Contrairement à la distro WSL (POC précédent, `../wsl`), Proxmox a ici
**son propre noyau, son propre réseau et sa propre mémoire** : rien n'est
partagé avec WSL, aucune neutralisation n'est nécessaire, et un arrêt ou un
plantage de la VM ne peut pas toucher les autres distributions WSL.

## Deux approches

- **Image VHDX préconstruite** (ce document) : `build.sh` sous Linux produit `proxmox-hyperv.vhdx`, puis `pvehv install` sous Windows. Le démarrage est rapide, mais il faut redistribuer une image de 5 Go.
- **Installeur Windows** ([installer/README.md](installer/README.md)) : il télécharge l'ISO officielle, pilote l'installeur Proxmox (mode automatique) ou démarre simplement sur l'ISO (mode natif). Rien à construire. C'est l'approche recommandée pour une distribution.

## Faisabilité

| Question | Réponse |
|---|---|
| « Sur tous les Windows » ? | **Non** : le rôle Hyper-V n'existe que sur **Pro, Enterprise, Education**. Sur Famille, `pvehv` s'arrête avec un message clair. |
| Droits ? | Administrateur, ou membre du groupe local « Administrateurs Hyper-V ». Activer le rôle demande l'admin **et un redémarrage** (une fois). |
| Ce poste | Windows 11 Pro 26300, i5-8600K, 64 Go : compatible. **Rôle Hyper-V pas encore activé.** Seulement 12 Go libres sur C: et 11 Go sur D: (le VHDX fait 6,7 Go et grossit avec les invités). |
| Cohabitation avec WSL | Oui : WSL2 et Hyper-V utilisent le même hyperviseur. Activer le rôle ne casse pas WSL, mais le redémarrage de Windows l'arrête. |
| VM dans Proxmox | Virtualisation imbriquée exposée par `pvehv install` (`ExposeVirtualizationExtensions`, mémoire statique). |

## Construire l'image (sous Linux/WSL, Docker requis)

```sh
./build.sh      # ~9 min -> out/proxmox-hyperv.vhdx (+ .sha256)
```

Tout se passe dans un conteneur (`builder/`) avec QEMU/KVM et un réseau QEMU
en mode utilisateur : **aucune modification réseau de l'hôte**.

1. ISO officiel `proxmox-ve_9.3-1.iso` (checksum vérifié) rendu automatique
   avec `proxmox-auto-install-assistant` et `build/answer.toml`
   (ext4/LVM, disque 32 Go, fr/Europe/Paris, DHCP, nom `proxmox.mshome.net`).
2. Installation automatique dans QEMU, UEFI + Secure Boot (clés Microsoft).
3. Premier démarrage par SSH -> `guest/customize.sh` :
   dépôt no-subscription + mise à jour, `hyperv-daemons`, pilotes Hyper-V dans
   l'initramfs, carte réseau renommée `nic0` quel que soit l'hyperviseur,
   `vmbr0` en DHCP + `vmbr1` NAT, chemin EFI de secours (shim signé),
   scellement (clés SSH, machine-id, journaux, fstrim) puis extinction.
4. Conversion en VHDX dynamique.

## Installer (Windows, PowerShell administrateur)

Une fois : activer Hyper-V puis redémarrer Windows.

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
```

Puis, depuis le dossier `windows\` (le `.cmd` contourne la stratégie
d'exécution PowerShell) :

```powershell
.\pvehv.cmd install -Image \\wsl.localhost\<distro>\<chemin>\hyperv\out\proxmox-hyperv.vhdx -Path D:\VMs -MemoryGB 8 -Cpu 4
```

`install` crée une VM Génération 2 : Secure Boot avec le modèle « Microsoft
UEFI Certificate Authority », mémoire statique, virtualisation imbriquée,
usurpation d'adresse MAC, « Default Switch ». Il configure aussi l'arrêt
propre de la VM quand Windows s'éteint et désactive les points de contrôle.
Il attend ensuite l'interface web et affiche l'URL et le mot de passe root.

Au premier démarrage, la VM se rend unique : nouveau machine-id, nouvelles
clés SSH, nouvelle CA PVE et nouveau certificat. Elle génère aussi un
**mot de passe root aléatoire**, affiché sur la console et publié vers
Windows (KVP, `pvehv password`). Change-le (`passwd`).

Web UI : `https://<ip>:8006` ou `https://proxmox.mshome.net:8006`.

## Réseau

- `vmbr0` : pont sur la carte de la VM, IP en DHCP via le Default Switch.
  Les invités sur `vmbr0` reçoivent leur propre IP du Default Switch, ce qui
  demande l'usurpation MAC (activée par `install`).
- `vmbr1` : pont NAT isolé `10.111.0.0/24` (passerelle `10.111.0.1`, IP
  statiques). Il fonctionne même si l'usurpation MAC est interdite (poste
  d'entreprise).
- L'IP du Default Switch change à chaque redémarrage de Windows.
  `pve-hv-hosts` met `/etc/hosts` à jour à chaque boot ; utilise le nom
  `proxmox.mshome.net` plutôt que l'IP.

## Testé (sous QEMU/KVM, en conditions proches de Hyper-V Gen2)

Démarrage d'une copie de l'image comme une VM neuve : NVRAM UEFI vide
(démarrage par `\EFI\BOOT\BOOTX64.EFI`), Secure Boot actif avec les clés
Microsoft, autre modèle de carte réseau (e1000 -> bien renommée `nic0`).

- `systemctl is-system-running` = running, aucun service en échec, SSH actif.
- Premier démarrage : nouveau machine-id, nouvelles clés, nouvelle CA,
  mot de passe aléatoire affiché sur la console et écrit dans le pool KVP.
- Interface web, connexion root@pam.
- Par l'API (`tests/api-test.sh`) : template Debian 13 -> CT non privilégié
  sur `local-lvm`, image OCI (docker.io/library/alpine) -> CT, ISO téléchargée
  par URL -> VM KVM qui démarre. Internet depuis les CT via le NAT `vmbr1`.
- Consoles noVNC (VM) et xterm.js (CT) dans un navigateur
  (`tests/ui-shot.js`).
- Arrêt ACPI avec invités en marche : Proxmox arrête ses invités puis
  s'éteint, disque sain.

## Non testé (impossible sans le rôle Hyper-V sur ce poste)

- **`pvehv.ps1` lui-même** : analyse syntaxique OK et message d'erreur
  « Hyper-V non activé » vérifié, mais aucune VM n'a été créée.
- **Acceptation du VHDX produit par `qemu-img` par Hyper-V.** C'est
  couramment utilisé, mais non vérifié ici.
- Le Secure Boot avec le modèle Hyper-V « Microsoft UEFI CA » : testé
  seulement avec les clés Microsoft d'OVMF.
- Les pilotes Hyper-V réels (`hv_netvsc` -> `nic0`, `hv_storvsc`) et la
  lecture KVP côté Windows (`pvehv password`).
- La virtualisation imbriquée sous Hyper-V. Ici, KVM fonctionnait à trois
  niveaux (WSL -> VM de test -> Proxmox -> VM).
- La durée laissée par Windows à l'arrêt propre de la VM.

## Points d'attention

- **Arrêt lent possible** : un invité qui ignore l'arrêt ACPI (ex. ISO live
  sans agent) fait attendre Proxmox jusqu'à 180 s avant de le couper.
  Réduire le délai par invité, ou arrêter les invités avant Windows.
- Disque : VHDX dynamique de 32 Go max ; `local` (ISO, templates) est sur la
  racine de 12 Go, `local-lvm` (disques d'invités) fait ~15 Go.
- Mot de passe initial visible sur la console tant que
  `/etc/issue.d/pve-hv-password.issue` existe.
- Image x86_64 uniquement.
