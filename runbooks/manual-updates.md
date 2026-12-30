# Updating What Nothing Updates

For a pull request by **Renovate**, or the alert **The 3-month check of what nothing updates is about to expire**. Most things update themselves:

| What | Who updates it |
|---|---|
| Services on the cluster and the VM | [Flux](../cluster/flux/README.md#image-updates), 3 days after a release |
| Raspberry Pi OS, Ubuntu, Docker, PostgreSQL | The [monthly patching](./monthly-patching.md) |
| k3s | The monthly patching, once you merged its pull request |
| Almost everything else | You, when Renovate opens a pull request. The table [below](#2-update-one-at-a-time) says what else each one needs |
| [Locked versions](../vm/README.md#locked-versions), and new major versions of a service | Only you. Nothing tells you about them except the alert |

Renovate looks every Saturday morning, and waits until a version is 3 days old. The issue **Dependency Dashboard** on GitHub lists all of them.

**To set it up**, install the [Renovate app](https://github.com/apps/renovate) for this repository only. Its settings are in [`renovate.json5`](../.github/renovate.json5).

If Renovate works, the 3-monthly check is a look at the list below and at the locked versions. Looking takes 5 minutes, and an update 10 to 30 each.

## 1. See What Is Behind

In the repository, on an up to date `main`:

```bash
newest() { curl -sIo /dev/null -w '%{redirect_url}' "https://github.com/$1/releases/latest" | sed 's|.*/tag/||'; }
image() { kubectl get "$2" -n "$1" "$3" -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/@.*//; s/.*://'; }
row() { printf '%-18s %-14s %s\n' "$1" "$2" "$3"; }
row SERVICE RUNNING NEWEST
row Flux "$(kubectl get ns flux-system -o jsonpath='{.metadata.labels.app\.kubernetes\.io/version}')" "$(newest fluxcd/flux2)"
row cert-manager "$(image cert-manager deploy cert-manager)" "$(newest cert-manager/cert-manager)"
row trust-manager "$(image cert-manager deploy trust-manager)" "$(newest cert-manager/trust-manager)"
row "External Secrets" "$(image external-secrets deploy external-secrets)" "$(newest external-secrets/external-secrets)"
row Kyverno "$(image kyverno deploy kyverno-admission-controller)" "$(newest kyverno/kyverno)"
row Cilium "$(image kube-system ds cilium)" "$(newest cilium/cilium)"
row Falco "$(image falco ds falco)" "$(newest falcosecurity/falco)"
row "Bitwarden CLI" "$(sed -n 's|.*/cli-\(v[^/]*\)/.*|\1|p' cluster/helm/cluster-secrets/values.yaml)" \
  "$(curl -s 'https://api.github.com/repos/bitwarden/clients/releases?per_page=60' | sed -n 's|.*"tag_name": "cli-\(v[^"]*\)".*|\1|p' | head -1)"
row "Node Exporter" "$(sed -n 's/^node_exporter_version: //p' cluster/ansible/group_vars/all.yaml)" "$(newest prometheus/node_exporter)"
row "Postgres Exporter" "$(sed -n 's/^postgres_exporter_version: //p' cluster/ansible/group_vars/all.yaml)" "$(newest prometheus-community/postgres_exporter)"
row k3s "$(kubectl get node master -o jsonpath='{.status.nodeInfo.kubeletVersion}')" "$(newest k3s-io/k3s)"
row Alpine "$(grep -o 'alpine:[0-9.]*' cluster/tools/Dockerfile | cut -d: -f2)" "$(grep -o 'alpine:[0-9.]*' vm/papra/docker-compose.yml | cut -d: -f2)"
```

- **External Secrets** may show the version of its chart, such as `helm-chart-3.0.0`. The two have the same number
- **Alpine** is for the backup's [tools image](../cluster/tools/README.md). Its newest is what Flux chose for the VM
- **k3s** can be a few weeks behind, since it waits for the first Sunday of the month

## 2. Update, One at a Time

Read the release notes first, which Renovate puts in the pull request, and stop at anything that says "breaking". Merge one, check that it works, and only then start the next. For a first number that changes, such as 2 to 3, take an evening.

| What | How | Check |
|---|---|---|
| Flux | [Updating Flux](../cluster/flux/README.md#updating-flux) | `kubectl get helmreleases -A` shows `True` on every row |
| cert-manager, trust-manager | The two `helm upgrade` commands in the [networking README](../cluster/helm/networking/README.md#2-deploy), with the new `--version`. Change it there too | `kubectl get certificate -A` shows `True` |
| External Secrets | The `helm upgrade` in the [cluster-secrets README](../cluster/helm/cluster-secrets/README.md#4-deploy), with the new `--version`. Change it there too | `kubectl get externalsecrets -A` shows `SecretSynced` |
| Kyverno | [Updating](../cluster/helm/kyverno/README.md#updating). Raise the chart's own `version` too | `kubectl get pods -n kyverno` |
| Cilium | [Updating](../cluster/helm/cilium/README.md#updating), one minor version at a time | `kubectl get vpnegress -A` shows `Safe`, with a `TESTED` after the update. **Never skip this one** |
| Falco, with its driver | [Updating](../cluster/helm/falco/README.md#updating) | `kubectl get pods -n falco` shows one running on each Pi |
| Bitwarden CLI | `cli.url` and `sha256` in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml), and `appVersion` in its `Chart.yaml`. [Below](#the-bitwarden-cli) | `kubectl get externalsecrets -A` |
| Operator's Go modules | [Below](#the-operator) | `kubectl get pods -n homecloud` |
| Tools image | Alpine's version in its `Dockerfile`, and the steps in its [README](../cluster/tools/README.md#changing-it). Do this every 3 months, even if Alpine is the same: a new build also has newer tools | [Back up now](../cluster/helm/vaultwarden/README.md#backups) |
| Exporters on the Pis | [Below](#the-exporters) | `up` in [Prometheus](https://prometheus.homecloud.internal) is `1` for each |
| Helm on the master | Merge, set `helm_sha256` as the pull request says, and run `deploy_helm.yaml` | `ssh master helm version --short` |
| k3s | Merge, and the [next patching](./monthly-patching.md) installs it. **One minor version a month**, such as 1.37 to 1.38. Not to wait, [start it by hand](./monthly-patching.md#by-hand) | `kubectl get nodes` |
| Terraform, for AWS and [Tailscale](../tailscale/README.md) | Merge, then `terraform init -upgrade` and `terraform plan` in that folder | It says `No changes` |
| Gluetun, Calibre and Immich's PostgreSQL on the VM | [Locked Versions](../vm/README.md#locked-versions) says when each can be unlocked, and how to test it | In the same place |

### The Bitwarden CLI

Set `V` to the new version. This prints the two lines for `cli` in the values:

```bash
V=2026.11.2
URL=https://github.com/bitwarden/clients/releases/download/cli-v$V/bw-oss-linux-arm64-$V.zip
echo "url: $URL"; echo "sha256: $(curl -fsSL "$URL" | shasum -a 256 | cut -d' ' -f1)"
```

### The Operator

```bash
cd cluster/operator
go get -u ./... && go mod tidy
make generate && make test
```

Raise `appVersion` in its [`Chart.yaml`](../cluster/helm/homecloud-operator/Chart.yaml), or the Pis keep the old one. Look at `GO_IMAGE` in the `Dockerfile` too.

### The Exporters

Their versions and checksums are in [`group_vars/all.yaml`](../cluster/ansible/group_vars/all.yaml). Renovate changes both. Then, on an up to date `main`:

```bash
cd cluster/ansible
ansible-playbook playbooks/deploy_node_exporter.yaml playbooks/deploy_postgres_exporter.yaml
```

This also restarts them. A download with another checksum is refused.

## 3. Set the Next Date

Set `expires` of `manual-updates` in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml) to 3 months from now, and push it to `main`.

## If an Update Breaks Something

Revert the commit and push. For cert-manager, trust-manager and External Secrets, which Flux does not manage, run `helm rollback <name> -n <namespace>`.
