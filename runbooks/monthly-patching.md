# Monthly Patching

On the first of each month, the machines update themselves:

| When | What | How |
|---|---|---|
| 3:00 | The five Pis: Raspberry Pi OS, its kernel, Docker and PostgreSQL, and k3s | One Pi at a time, by an [Argo workflow](../cluster/helm/patching/values.yaml). About 10 minutes each |
| 5:00 | The VM: Ubuntu and Docker | A timer on the VM |
| At the next start of the PC | WSL, with its kernel | The script that starts the VM |

Each service on the cluster is away for a few minutes while its Pi restarts. So is Pi-hole, and with it the internet for devices that use only that.

The **version of k3s** is one that you approved: [Renovate](./manual-updates.md) opens a pull request for a new one, and merging it is what the next patching installs. Everything else is the newest that Raspberry Pi OS, Ubuntu and Docker offer.

## What Keeps It Safe

1. **It does not start** while there is a critical alert, while a Pi is not ready, or when a backup is older than 36 hours
2. **worker3 goes first**, then the other workers, the master, and postgres. The next one only starts once Kubernetes, Cilium and Falco work on the last one
3. **It stops at the first problem.** That Pi gets no new work, and the others stay as they were
4. **At the end** it waits for every service, and tests the [VPN lockdown](../cluster/helm/homecloud-operator/README.md#vpnegress) again

The alerts about Pis that are down are silent meanwhile, and so is the one about Prometheus. A [maintenance window](../cluster/helm/homecloud-operator/README.md#maintenancewindow) does that, for 3 hours at most.

To see how it went, open **Workflows** in Argo, or:

```bash
kubectl get workflows -n argo -l workflows.argoproj.io/cron-workflow=patching
kubectl logs -n argo -l app.kubernetes.io/name=patching --tail=20 --prefix
```

## When It Fails

**First find out where it stopped.** The last lines of the log above say so. Then:

| It says | Do this |
|---|---|
| `Nothing was changed` | It lists what is wrong: an alert, a Pi, or a backup. Solve that, and [start it again](#by-hand) |
| `The patching of ... failed` | On that Pi: `journalctl -u homecloud-patch-run -n 80` |
| `Gave up after ...: restarting` | The Pi did not come back. Look at its lights and its screen. If it does not start, [replace the card](./replace-card.md) |
| `Gave up after ...: Kubernetes on` | On that Pi: `journalctl -u k3s-agent -n 50`, or `-u k3s` on the master |
| `Gave up after ...: Cilium and Falco` | `kubectl get pods -A -o wide --field-selector spec.nodeName=<pi>`. A new kernel can be too new for [Falco's module](../cluster/helm/falco/README.md#updating) |
| `Gave up after ...: every service` | `kubectl get pods -A \| grep -v -e Running -e Completed` |
| `Pods in ... can get around the VPN` | **Do this one now.** `kubectl scale -n <namespace> deploy --all --replicas=0`, then see [Cilium](../cluster/helm/cilium/README.md#troubleshooting) |

A Pi that was left out of service has `SchedulingDisabled` in `kubectl get nodes`. Once it is fine: `kubectl uncordon <pi>`. Then [start it again](#by-hand). A Pi that is up to date already only restarts.

**On the VM**: `journalctl -u homecloud-patch -n 80`. The nightly history in [Gitea](../vm/README.md#backups) has a commit named "Before the monthly updates".

### Going Back

- **k3s**: the version from before is still on the Pi. On a worker:

  ```bash
  sudo cp /var/lib/homecloud/patch/k3s-before /usr/local/bin/k3s && sudo systemctl restart k3s-agent
  ```

  The master cannot go back a minor version (the second number) like this, because its database has changed. A copy from before is in `/var/lib/rancher/k3s/server/db/snapshots/before-patching-*`, see [The SSD Is Dead](./replace-card.md#the-ssd-is-dead). In both cases set the old version in the two places that Renovate changed, or the next patching installs it again
- **A package**: `/var/log/apt/history.log` has the versions. `sudo apt install <package>=<old version>`, and `sudo apt-mark hold <package>` until it is fixed

## By Hand

The same as at 3:00, with all of its checks. It takes about an hour:

```bash
kubectl get cronworkflow patching -n argo -o json |
  jq '{apiVersion, kind: "Workflow", metadata: {generateName: "patching-", namespace: "argo"}, spec: .spec.workflowSpec}' |
  kubectl create -f -
kubectl get workflows -n argo -w
```

**Without Argo**, or for one Pi, from your Mac. This does not look at alerts or backups first:

```bash
cd cluster/ansible
ansible-playbook playbooks/patch.yaml                    # All of them
ansible-playbook playbooks/patch.yaml --limit worker3    # One
```

**The VM**: `ssh homecloud@vm sudo systemctl start homecloud-patch`

## Skipping a Month

Set `enabled: false` in the [chart's values](../cluster/helm/patching/values.yaml), and push it to `main`. After 40 days without an update, you get an alert for each Pi. For the VM: `sudo systemctl disable --now homecloud-patch.timer`, until the next time Ansible runs there.

## Setting It Up

`deploy_patch.yaml` creates an SSH key on the master, gives it to Argo, and lets each Pi accept it for three requests only: start the patching, ask how it went, and restart. Run it once Argo is installed, and again after a Pi got a new card:

```bash
cd cluster/ansible && ansible-playbook playbooks/deploy_patch.yaml
```
