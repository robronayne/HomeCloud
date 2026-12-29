#!/bin/bash
# Runs the playbook in ../ansible inside the VM. bootstrap.ps1 calls it. Usage:
#   run_playbook.sh                  the whole VM
#   run_playbook.sh --tags stacks    one part of it
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")/../ansible"

# The repository sits on the Windows drive, where every folder looks world-writable.
# Ansible ignores ansible.cfg in such a folder unless it is named outright.
export ANSIBLE_CONFIG="$PWD/ansible.cfg"

# This is the VM itself, so there is nothing to SSH to
exec ansible-playbook playbooks/site.yaml -e ansible_connection=local "$@"
