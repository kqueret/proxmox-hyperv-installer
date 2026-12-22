# Installeur Windows : Proxmox VE dans Hyper-V

Assistant graphique (PowerShell + WinForms, sans dépendance) qui :

1. télécharge l'**ISO officielle** depuis `enterprise.proxmox.com/iso/` et vérifie son SHA256 (via `SHA256SUMS`) ;
2. pose les questions de l'installeur Proxmox : licence, disque/FS, pays/fuseau/clavier, mot de passe root et e-mail, réseau (FQDN, DHCP ou statique) ;
3. crée la VM Hyper-V : Gen2, Secure Boot avec le modèle *Microsoft UEFI CA*, virtualisation imbriquée, MAC spoofing, mémoire statique, VHDX dynamique ;
4. lance l'**installation automatique** de l'installeur officiel, avec l'ISO non modifiée ;
5. configure Proxmox pour Hyper-V : dépôt no-subscription, `hyperv-daemons`, pilotes hv dans l'initramfs, vmbr0 en DHCP (nom `nic0` stable), vmbr1 en NAT pour les invités, chemin EFI de secours ;
6. affiche l'URL `https://<ip>:8006`.

Mode **natif** : la VM est créée et démarre sur l'ISO, et l'installeur officiel s'ouvre dans `vmconnect`. Aucune automatisation, aucune configuration ensuite.

## Utilisation

```
Install-Proxmox.exe                      assistant, sans console (UAC demandé par le manifeste)
Install-Proxmox.cmd                      idem via cmd (une console peut apparaître brièvement)
Install-Proxmox.cmd -Config conf.json    assistant pré-rempli
Install-Proxmox.cmd -Config conf.json -Unattended
Install-Proxmox.cmd -DryRun -OutDir C:\tmp\x   génère answer.toml + answer.vhd + clé SSH, sans Hyper-V
Install-Proxmox.cmd -Render C:\tmp\shots       captures PNG des pages (tests)
```

`Install-Proxmox.exe` est un lanceur C# de 25 Ko : manifeste `requireAdministrator`, puis `powershell.exe` lancé sans fenêtre (`CreateNoWindow`). Il transmet ses arguments au script, mais la sortie console de `-DryRun` et de `-Unattended` n'est visible qu'avec le `.cmd`. Pour le recompiler : `launcher\build-launcher.cmd`, qui utilise le `csc.exe` du .NET Framework 4 fourni avec Windows (aucun SDK requis). L'exe n'est pas signé : SmartScreen peut afficher un avertissement s'il est téléchargé depuis Internet.

`conf.json` reprend les clés de `Get-PveDefaults` (`lib/Engine.ps1`), par exemple :
`{"Mode":"auto","EulaAccepted":true,"RootPassword":"...","DiskGB":64,"MemoryGB":8,"Keyboard":"fr"}`.

Depuis une release : décompresser le zip, puis lancer `Install-Proxmox.exe`. Si le zip vient d'Internet, ouvrir ses *Propriétés* et cocher *Débloquer* avant de décompresser. SmartScreen peut quand même avertir, car l'exe n'est pas signé.

Prérequis : Windows Pro, Entreprise ou Éducation, rôle Hyper-V activé (`Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All` puis redémarrage), droits administrateur, client OpenSSH de Windows (installé par défaut).

Journal : `%LOCALAPPDATA%\ProxmoxHV\install-*.log`.

## Comment l'installation automatique fonctionne avec l'ISO officielle

On ne reconstruit pas l'ISO : il faudrait `proxmox-auto-install-assistant`, un outil Linux.

- Quand l'ISO ne contient pas de `auto-installer-mode.toml`, son GRUB propose quand même *Advanced Options > Install Proxmox VE (Automated)*. Cette entrée ouvre un shell qui attend `proxmox-fetch-answer <mode> >/run/automatic-installer-answers` puis `exit`.
- L'installeur crée un petit **VHD fixe** (16 Mo, MBR + FAT16, étiquette `PROXMOX-AIS`) qui contient `answer.toml`, en .NET pur (`lib/AnswerDisk.ps1`), et l'attache en SCSI LUN1.
- Il pilote le menu GRUB puis tape la commande avec `Msvm_Keyboard` (TypeKey/TypeText, WMI Hyper-V), comme le fait Packer : `End Enter`, `End Up Up Up Enter`, puis `proxmox-fetch-answer partition proxmox-ais >/run/automatic-installer-answers`, `exit`.
- Il surveille le remplissage du VHDX pour confirmer le démarrage, avec jusqu'à 4 essais. Le fichier de réponses s'arrête par `reboot-mode = "power-off"` : l'extinction de la VM marque la fin de l'installation.
- Il retire le disque de réponses (il contient le mot de passe) et l'ISO, puis redémarre la VM.
- `answer.toml` ajoute une clé SSH générée sur Windows (`ssh-keygen.exe`). Le post-install passe par `scp.exe` et `ssh.exe` (`guest/postinstall.sh`).
- L'IP est trouvée dans cet ordre : KVP Hyper-V, IP statique, ARP par adresse MAC, balayage ping du sous-réseau du vEthernet, enfin DNS `*.mshome.net`.

## Tests réalisés (sans Hyper-V : le rôle n'est pas activé sur ce poste)

| Test | Résultat |
|---|---|
| Analyse syntaxique PowerShell 5.1 des 3 scripts | 0 erreur |
| `-Render` : 10 pages de l'assistant, accents (UTF-8 BOM) | OK |
| `-DryRun` sur Windows : answer.toml pour ext4, xfs, zfs, btrfs, statique (`filter.ID_NET_DRIVER`), mot de passe avec `"` et `\` | 5/5 validés par `proxmox-auto-install-assistant validate-answer` |
| answer.vhd généré par Windows : format vpc, footer, FAT16 | `qemu-img`, `fsck.vfat`, `mdir` OK |
| **Installation complète** : ISO officielle 9.3-1 + answer.vhd de Windows + séquence de touches exacte (QEMU, OVMF Secure Boot) | installé puis éteint (power-off) |
| Post-install lancé **depuis Windows** (ssh.exe/scp.exe, clé de `New-PveSshKey`) | toutes les étapes, rc 0 |
| Après redémarrage | `running`, 0 unité en échec, `nic0` + vmbr0 DHCP, /etc/hosts à jour, 3 modules hv dans l'initramfs, Secure Boot actif, UI 200 |
| `Get-PveIsoList` (SHA256SUMS réel) | 9.3-1, 9.2-1, 9.1-1, 8.4-1… |
| `Get-PveIso` : téléchargement en streaming (miroir local), SHA256 faux rejeté puis fichier supprimé, ISO existante vérifiée | OK |

Bugs trouvés par ces tests et corrigés :
- PowerShell 5.1 + `$ErrorActionPreference='Stop'` + `2>&1` : une ligne écrite sur stderr par ssh, même informative comme celle de grub-install, devenait une erreur fatale. Corrigé dans `Invoke-PveNative`.
- Variables de journal non initialisées en mode strict.

## Testé sur Hyper-V réel (2026-12-22, Windows 11 Pro 26300, Default Switch)

Mode automatique, ISO 9.3-1, disque de 16 Go, 4 vCPU, 8 Go de RAM : **7 min de bout en bout**. L'installation elle-même prend ~2 min, la post-installation avec mise à jour ~3 min.
- La première version utilisait `TypeText`, qui envoyait du charabia (`xxddxdDvvxx`) : Hyper-V traduit le texte selon la disposition **AZERTY de l'hôte**. Elle a été remplacée par `TypeScancodes` en disposition US. Fonctionne. `TypeKey` (Fin, Haut, Entrée) suffit pour le menu.
- IP trouvée en 17 s. UI joignable en 200 par l'IP et par `proxmox.mshome.net`. SSH par clé, système `running` sans unité en échec, Secure Boot actif, `hv-kvp-daemon` actif, `/dev/kvm` présent (imbrication OK), vmbr1 NAT présent.
- Avec 16 Go de disque, il n'y a pas de `local-lvm` : 4 Go de swap et 11,5 Go de root ne laissent pas de place pour un volume de données. Il faut viser 32 Go ou plus pour héberger des invités.

## Pas encore testé

- Les délais (25 s avant le menu, 90 s avant le shell) sur une machine plus lente.
- `disk-list = ["sda"]` suppose que le VHDX système est le premier disque SCSI.
- Le mode natif : il est simple (VM + DVD), mais n'a pas été exécuté.

## Limites et choix

- Mot de passe : il transite en clair dans `answer.toml`, sur un VHD supprimé après l'installation. Il apparaît aussi dans la fenêtre de l'assistant (le champ est masqué).
- `-Unattended` avec `-Config` : le mot de passe est en clair dans le JSON.
- Une seule VM est gérée par nom. Si la VM existe déjà, l'installeur refuse de continuer.
- Avec Windows PowerShell 5.1, les arguments passés à `ssh.exe` perdent leurs guillemets doubles. Les commandes distantes n'utilisent donc que des guillemets simples.
