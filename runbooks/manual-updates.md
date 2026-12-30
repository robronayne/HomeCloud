# Updating What Nothing Updates

For the alert **The 3-month check of what nothing updates is about to expire**. Flux updates the services, on the cluster and the VM. This is the rest. Looking takes 5 minutes, and an update 10 to 30 each.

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
row "Node Exporter" "$(grep -o 'download/v[0-9.]*' cluster/ansible/roles/node_exporter/tasks/main.yaml | head -1 | cut -d/ -f2)" "$(newest prometheus/node_exporter)"
row "Postgres Exporter" "$(grep -o 'download/v[0-9.]*' cluster/ansible/roles/postgres_exporter/tasks/main.yaml | head -1 | cut -d/ -f2)" "$(newest prometheus-community/postgres_exporter)"
row k3s "$(kubectl get node master -o jsonpath='{.status.nodeInfo.kubeletVersion}')" "$(newest k3s-io/k3s)"
row Alpine "$(grep -o 'alpine:[0-9.]*' cluster/tools/Dockerfile | cut -d: -f2)" "$(grep -o 'alpine:[0-9.]*' vm/papra/docker-compose.yml | cut -d: -f2)"
```

- **External Secrets** may show the version of its chart, such as `helm-chart-3.0.0`. The two have the same number
- **Alpine** is for the backup's [tools image](../cluster/tools/README.md). Its newest is what Flux chose for the VM
- **A Pi's own packages** and the VM's are not in this list

## 2. Update, One at a Time

Read the release notes first, and stop at anything that says "breaking". Push one, check that it works, and only then start the next. For a first number that changes, such as 2 to 3, take an evening.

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
| Tools image | Alpine's version in its `Dockerfile`, and the steps in its [README](../cluster/tools/README.md#changing-it). Do this every time, even if Alpine is the same: a new build also has newer tools | [Back up now](../cluster/helm/vaultwarden/README.md#backups) |
| Exporters on the Pis | [Below](#the-exporters) | `up` in [Prometheus](https://prometheus.homecloud.internal) is `1` for each |
| k3s | Nothing holds its version yet. `deploy_kubernetes.yaml` moves every Pi to the newest one, so only run it when you mean to, inside a [`MaintenanceWindow`](../cluster/helm/homecloud-operator/README.md#maintenancewindow) | `kubectl get nodes`, then `kubectl get vpnegress -A` |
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

Change the version everywhere it appears in the tasks of [`node_exporter`](../cluster/ansible/roles/node_exporter/tasks/main.yaml) and [`postgres_exporter`](../cluster/ansible/roles/postgres_exporter/tasks/main.yaml), then:

```bash
cd cluster/ansible
ansible-playbook playbooks/deploy_node_exporter.yaml playbooks/deploy_postgres_exporter.yaml
ansible all -b -m systemd -a "name=node_exporter state=restarted"
ansible database_node -b -m systemd -a "name=postgres_exporter state=restarted"
```

The playbooks replace the program but do not restart it when it already runs, which is what the last two lines are for.

## 3. Set the Next Date

Set `expires` of `manual-updates` in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml) to 3 months from now, and push it to `main`.

## If an Update Breaks Something

Revert the commit and push. For cert-manager, trust-manager and External Secrets, which Flux does not manage, run `helm rollback <name> -n <namespace>`.
