# Patching Helm Chart

Updates the five Pis on the first of each month, one at a time. What it does, how it stays safe, and what to do when it stops is in the [runbook](../../../runbooks/monthly-patching.md).

| Part | What it is |
|---|---|
| [`cronworkflow.yaml`](./templates/cronworkflow.yaml) | The steps, as an [Argo](../argo-workflows/README.md) workflow. Each one runs on another Pi than the one it restarts |
| [`patch.sh`](./files/patch.sh) | What each step does |
| [`rbac.yaml`](./templates/rbac.yaml) | What it may do in Kubernetes: move services off a Pi, open a maintenance window, and test the VPN lockdown |
| [`homecloud-patch`](../../ansible/roles/patch/files/homecloud-patch.sh) | The part on each Pi, installed by [Ansible](../../ansible/README.md) |

The workflow has an SSH key, which each Pi accepts for three requests only: start the patching, ask how it went, and restart. The Pi itself decides what a request does. So whoever steals the key can update and restart your Pis, and nothing else.

## Installation

Flux deploys it. It needs the key once, after Argo is installed:

```bash
cd ../../ansible
ansible-playbook playbooks/deploy_patch.yaml
```

## Values

| Value | Default | Description |
|---|---|---|
| `schedule` | The first of each month at 3:00 | When |
| `enabled` | `true` | `false` stops the monthly patching |
| `k3sVersion` | | The version to have afterwards. Renovate raises it, here and in [`group_vars/all.yaml`](../../ansible/group_vars/all.yaml) |
| `workers`, `master`, `database` | | The Pis and their fixed addresses, in this order |
| `backups` | | Backups that have to be younger than 36 hours, or nothing starts |
| `guards` | Cilium and Falco | What has to run on a Pi again before the next one starts. Empty in [QA](../../../qa/README.md), which has neither |
| `window` | `3h` | How long the alerts about the Pis are silent, at most |
