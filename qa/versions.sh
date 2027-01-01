# shellcheck shell=bash
# The versions of the real playbooks, so that a new one there is tried here too
versions() { sed -nE 's/^(k3s|node_exporter|postgres_exporter|helm)_(version|sha256): *([^ ]+).*/\1_\2=\3/p' "$1/cluster/ansible/group_vars/all.yaml" | awk -F= '{print toupper($1) "=" $2}'; }
