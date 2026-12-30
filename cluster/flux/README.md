# Flux

[Flux](https://fluxcd.io/) keeps the cluster the same as the `main` branch. Push a change to a chart, and it is deployed within a few minutes. It also updates container images by itself, 3 days after their release.

| Folder | Contents |
|---|---|
| `flux-system/` | Flux itself, and what it reads |
| `releases/` | The charts from [`helm/`](../helm/README.md) to deploy, and their image versions |
| `images/` | Which image versions to install automatically |

Flux does not manage cert-manager, trust-manager, External Secrets, the Argo CRDs, or Traefik. Those are still installed as their READMEs describe.

## Changing a Service

Edit its chart, commit, and push to `main`. Flux checks every minute.

Image versions are the exception. Flux uses the ones in [`releases.yaml`](./releases/releases.yaml), not the ones in each chart's `values.yaml`, which are only for installing by hand.

**Do not use `helm upgrade` on these charts.** Flux replaces the change with what is on `main`. To try something by hand, pause the service first:

```bash
flux suspend helmrelease -n monitoring grafana
flux resume helmrelease -n monitoring grafana   # Back to main
```

## Image Updates

A new version waits for 3 days, so that others find out first if it is broken or was tampered with:

1. Flux looks for new images every 6 hours, and writes them to the branch `image-updates`, or `image-updates-vm` for the VM
2. Every morning, a [GitHub Action](../../.github/workflows/image-updates.yml) puts those that are 3 days old on `main`. GitHub sends you an email if that fails
3. Flux deploys them, and the VM does at night. Run `git pull` before you push

- **To see what is waiting**, open the last run under [Actions](https://github.com/robronayne/HomeCloud/actions/workflows/image-updates.yml)
- **Not to wait**, such as for a fix of a security problem, choose **Run workflow** there and enter the name, such as `grafana`, or `all`
- **A project that releases every day** would wait forever, so after 14 days it gets the newest version that is 3 days old
- **Do not edit those branches.** They are deleted and made again

- **Minor and patch versions are automatic.** Major ones are not: change the `range` in [`images.yaml`](./images/images.yaml)
- **Python stays on 3.13**, and **Pi-hole** has dates for versions, so it gets all of them
- **To undo an update**, revert the commit and skip that version in its `range`, as gluetun does, or Flux installs it again
- **To pause all updates**, add `suspend: true` in [`automation.yaml`](./images/automation.yaml). For a few hours, a [`MaintenanceWindow`](../helm/homecloud-operator/README.md#maintenancewindow) does it for you, except for versions that are 3 days old already: those also arrive during a window, at 9:00 or 10:00
- **The VM's containers are included.** Their versions are in [`vm-images.yaml`](./images/vm-images.yaml), and Flux writes them into the compose files in [`vm/`](../../vm/README.md#updates). The VM deploys them itself, at 04:00

The scraper image is not included. Every job already downloads the newest one.

## Adding a Service

1. Add the chart to [`helm/`](../helm/README.md)
2. Add it to [`releases.yaml`](./releases/releases.yaml), and any new namespace to [`namespaces.yaml`](./releases/namespaces.yaml)
3. If it uses one of the kinds from [homecloud-operator](../helm/homecloud-operator/README.md), such as `HomeService`, give it the same `dependsOn` as the others
4. Add its image to [`images.yaml`](./images/images.yaml), and the version to its entry in `releases.yaml`:

```yaml
  values:
    image:
      tag: v1.2.3 # {"$imagepolicy": "flux-system:my-app:tag"}
```

Kyverno, Cilium and Falco use the official charts, so they have no entry in `images.yaml`. Their READMEs show how to update them. Kyverno is also the only one that is not deployed on every commit: raise the version in its `Chart.yaml` after a change.

Removing a service from `releases.yaml` does not uninstall it, because that can delete its data. Run `kubectl delete helmrelease -n <namespace> <name>` too.

## Installation

Install the command line tool with `brew install fluxcd/tap/flux`. Then, from `cluster/`:

```bash
kubectl apply --server-side -f flux/flux-system/gotk-components.yaml
flux create secret git flux-system --ssh-key-algorithm=ed25519 \
  --url=ssh://git@github.com/robronayne/HomeCloud.git
```

This prints a public key. On GitHub, open the repository's **Settings → Deploy keys → Add deploy key**, paste it, and tick **Allow write access**, which image updates need. Then:

```bash
kubectl apply -f flux/flux-system/sync.yaml
```

On a new cluster, some services still need the manual steps in the [Helm README](../helm/README.md#fresh-install), such as the VPN key and Vaultwarden. Flux keeps trying until they work.

## Updating Flux

Flux does not update itself. Upgrade the command line tool, then run this from `cluster/` and push:

```bash
flux install --export \
  --components-extra=image-reflector-controller,image-automation-controller \
  > flux/flux-system/gotk-components.yaml
```

## Troubleshooting

```bash
flux get all -A --status-selector ready=false   # What is not working, and why
flux get images policy                          # The version picked for each image
flux reconcile source git flux-system           # Check main now
```
