# HomeCloud Operator Helm Chart

Runs the cluster's own operator, and teaches Kubernetes five kinds of things that only this house has. The code is in [`cluster/operator`](../../operator/README.md), written in Go.

| Kind | What it does |
|---|---|
| [`HomeService`](#homeservice) | Makes one entry into a page, a name, a network rule, an uptime check, and a tile on the home page |
| [`ExpiringCredential`](#expiringcredential) | Reminds you before a key expires. When it changes, restarts what uses it and checks that it works |
| [`MaintenanceWindow`](#maintenancewindow) | Silences the alerts of a Pi while you work on it, and pauses scheduled jobs and updates |
| [`VolumeBudget`](#volumebudget) | Alerts when a volume grows too large, and stops the service before the card is full |
| [`VpnEgress`](#vpnegress) | Locks a namespace down to the VPN, and tests that nothing gets around it |

```bash
kubectl get homeservices,expiringcredentials,volumebudgets,vpnegresses -A
kubectl get maintenancewindows
kubectl describe volumebudget -n monitoring prometheus   # Why, for any of them
```

Alerts about all of them are in [`alerts.yaml`](../prometheus/files/alerts.yaml).

## HomeService

One entry for a service, next to its chart. Most charts have a `homeService` section in their `values.yaml`:

```yaml
homeService:
  displayName: Grafana           # Also the name of its check in Uptime Kuma
  port: http                     # Of the Kubernetes Service with the same name
  check: {path: /api/health}
  home: {order: 190, icon: grafana, about: Dashboards}
```

It becomes `https://grafana.homecloud.internal`, a check in [Uptime Kuma](../uptime-kuma/README.md), and a tile in [Glance](../glance/README.md). It also lets Traefik through the [Cilium rules](../cilium/README.md#the-rules), and nobody else.

| Where it runs | Use | Its list |
|---|---|---|
| In the cluster | `location: cluster`, the default | The chart of the service |
| On the WSL VM | `location: vm`. Gets a name that points at the VM. With `https: true` it goes through Traefik | [`vm-services`](../vm-services/values.yaml), which the VM's proxy reads too |
| Nothing to open, such as DNS | `location: external`. Only a check, or a line on the home page | [Uptime Kuma](../uptime-kuma/values.yaml) and [Glance](../glance/values.yaml) |

Every field: `kubectl explain homeservice.spec --recursive`.

- **If two services want the same address or name**, the older one keeps it, and the other says so in its status
- **Checks you add in Uptime Kuma by hand** are left alone

## ExpiringCredential

```yaml
apiVersion: homecloud.internal/v1alpha1
kind: ExpiringCredential
metadata: {name: protonvpn, namespace: vpn}
spec:
  secretName: protonvpn                   # Restart when this secret changes
  restart: [{kind: Deployment, name: gluetun}]
  vaultItem: protonvpn-wireguard-cluster  # The year starts when its password last changed
  lifetime: 365d
  verify:                                 # Then run this, which must not print your home address
    exec: https_proxy=http://127.0.0.1:8888 wget -qO- https://ipinfo.io/ip
    mustNotEqual: homeAddress
```

They are in the [cluster-secrets values](../cluster-secrets/values.yaml), next to the secret. Something that is not in Vaultwarden, or a chore such as the [restore drill](../../../backups/restore-drill.md), can have a date instead, as `expires: "2027-06-30"`. After doing it, change the date. You get an alert 30 days ahead, or whatever `remindBefore` says.

**Save a key on the day you create it**, or the reminder comes late. Only a new password starts the year again. A new name or note does not.

The operator never sees the vault. External Secrets reads the date for it, and nothing else of the item.

## MaintenanceWindow

Before you work on a Pi, run a playbook, or turn something off:

```bash
kubectl create -f - <<'END'
apiVersion: homecloud.internal/v1alpha1
kind: MaintenanceWindow
metadata: {name: worker1-ssd}
spec: {machines: [worker1], duration: 2h, reason: New SSD}
END
```

- **Silenced**: that Pi being down, Kubernetes on it being down, and Falco's alert about changed startup files. Everything else still reaches you
- **Paused**: the scheduled scrapers and Flux's image updates, unless you set `keepWorkflows` or `keepImageUpdates`. What you paused yourself stays paused
- **Not checked**: Prometheus, if its volume is on one of these Pis. Uptime Kuma sends that alert itself, so a silence does not stop it. The same goes for every service with `alert: true` in its `check`. If it is still down when the window ends, you get the alert a few minutes later
- **Your phone** says when it starts and ends

It ends by itself. To end it early, delete it: `kubectl delete maintenancewindow worker1-ssd`. To plan one, add `start: "2027-01-03T03:00:00-08:00"`.

## VolumeBudget

`local-path` keeps volumes on the microSD card and does not enforce their size, so one service can fill a Pi. The operator measures each volume every 5 minutes.

```yaml
persistence:
  budget:
    softLimit: 512Mi  # Above this, an alert
    hardLimit: 1Gi    # At this, the service is stopped
```

**A stopped service starts again** once the volume is below the soft limit. A stopped service cannot clean up, so either raise the limits, or delete something from its folder in `/var/lib/rancher/k3s/storage` on the Pi.

[Vaultwarden](../vaultwarden/README.md) and [Pi-hole](../pihole/README.md) have no hard limit, because passwords and DNS matter more than the card. If a size cannot be measured, nothing is stopped, and you get an alert after an hour.

## VpnEgress

Pods in the namespaces under `vpnEgress` in [`values.yaml`](./values.yaml) reach only the cluster and the Pis. What visits websites goes through [Gluetun](../gluetun/README.md). To use it, a pod takes the proxy settings from a ConfigMap that the operator creates in each namespace:

```yaml
envFrom:
  - configMapRef:
      name: vpn-proxy
```

**Pods that talk to a few known services**, such as ntfy or the Vaultwarden backup, are under `directInternet` there. The chart gives each one a second network policy, which lets it reach the internet over HTTPS without the VPN, but not other devices at home. To see them: `kubectl get networkpolicy -A`.

Every 6 hours, and after every update of Cilium, 6 test pods in each namespace try to reach the internet directly. There are 6 because [a mistake in Cilium](../cilium/README.md#two-settings-that-must-stay) once let only some pods through.

| Result | Meaning |
|---|---|
| `Safe` | No test pod got out. They are not on that list |
| `Leak` | At least one did. You get an alert within minutes |
| `Inconclusive` | The internet or Gluetun was down, so the test proves nothing. After a day of these you get an alert |

To test now, restart the test's clock: `kubectl patch vpnegress -n apps vpn --subresource=status --type=merge -p '{"status":{"testedAt":null}}'`. It starts within 5 minutes.

## Installation

Flux installs it before the charts that need it. By hand, from `cluster/`, with the namespaces under `vpnEgress` created first:

```bash
helm upgrade --install homecloud-operator ./helm/homecloud-operator -n homecloud --create-namespace --wait
```

**Helm never updates a CRD that exists.** Flux does. By hand, run `kubectl apply --server-side -f ./helm/homecloud-operator/crds` after a change.

GitHub [builds the image](../../../.github/workflows/docker-build-operator.yml) when the code changes on `main`. `robronayne/homecloud-operator` has to be **public** on Docker Hub, because the login for private images comes from a chart that needs the operator. It has no secrets in it.

## What It May Do

| Can | Only in |
|---|---|
| Read secrets | `apps`, `dns`, `monitoring`, `vpn` |
| Restart, stop, and start services | Those, and `portainer` |
| Run a command in a pod | `vpn` |
| Change Ingresses, NetworkPolicies, and Cilium rules | Everywhere |

It has no access to `vault`, so it can neither read the login of the vault nor stop Vaultwarden. The part that measures volumes runs as root, because the files belong to many users, but it cannot write to them and has no access to Kubernetes.

**If the operator stops, nothing it made goes away.** Pages, names, and the lockdown stay. Only the watching stops, and you get an alert after 15 minutes.

## Troubleshooting

```bash
kubectl logs -n homecloud deploy/homecloud-operator
kubectl logs -n homecloud ds/homecloud-operator-agent   # Measures the volumes
```

- **A service has no check or no name**: `kubectl describe homeservice -n <namespace> <name>`. It is tried again until it works
- **A volume is `Unknown`**: its Pi is off, or the claim has no volume yet
- **Removing the chart** removes the lockdown and every page. Do not, unless you mean to
