#!/bin/bash
# First launch of the Proxmox-VE WSL distribution: set the root password used
# to log into the web UI (realm "Linux PAM standard authentication").
set -ue

if passwd -S root 2>/dev/null | awk '{exit ($2=="P")?0:1}'; then
    echo 'root password already set, skipping'
    exit 0
fi

echo 'Proxmox VE on WSL'
echo 'Choose the root password, used to log into the web UI as root@pam.'
until passwd root; do echo 'Try again.'; done

echo
echo 'Web UI: https://localhost:8006  (user: root, realm: Linux PAM)'
echo 'Keep a WSL session open (or run: wsl -d <name> --exec sleep infinity)'
echo 'otherwise WSL stops the distribution when idle.'
