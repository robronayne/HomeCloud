#!/bin/bash
# Runs as root in a fresh distro, from bootstrap.ps1. Does only what Ansible needs to
# take over: a user, sudo, systemd, and Ansible itself. Safe to run again.
set -euo pipefail

user="${1:-homecloud}"
restart_marker=/var/lib/homecloud/wsl-restart-needed

mkdir -p /var/lib/homecloud

if ! id "$user" &>/dev/null; then
  # 1000 matches PUID and PGID in the compose files
  useradd --create-home --uid 1000 --user-group --shell /bin/bash "$user"
fi
usermod -aG sudo "$user"

echo "$user ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-homecloud
chmod 440 /etc/sudoers.d/90-homecloud

# Ansible writes the full file later. This is enough to log in as the right user.
if ! grep -Eq "^default *= *$user\$" /etc/wsl.conf 2>/dev/null; then
  printf '[boot]\nsystemd=true\n\n[user]\ndefault=%s\n' "$user" > /etc/wsl.conf
  touch "$restart_marker"
fi

if ! command -v ansible-playbook &>/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq ansible
fi

ansible --version | head -1
