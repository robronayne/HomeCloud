# Uptime Kuma Helm Chart

[Uptime Kuma](https://uptime.kuma.pet/) checks every service once a minute and keeps 90 days of history. Its web page is **https://uptime-kuma.homecloud.internal**.

| Group | Checks |
|---|---|
| Services | Every web page, the way you open it: through DNS, Traefik, and HTTPS. A bad certificate counts as down |
| VM Services | Each service on the [WSL VM](../../../vm/README.md), through Tailscale and the VM's own proxy |
| Infrastructure | Kubernetes, PostgreSQL, Loki, Tailscale, the VPN, and DNS |
| Machines | All five Pis, and the VM |

A service is down after 3 failed checks in a row, so a quick restart does not count. [Glance](../glance/README.md) and the **Services - Health** dashboard in Grafana show the same results.

## Installation

Run this from `cluster/`, after [networking](../networking/README.md):

```bash
helm upgrade --install uptime-kuma ./helm/uptime-kuma -n monitoring
kubectl rollout status -n monitoring deploy/uptime-kuma
```

## Logging In

The username is `admin`. The password is generated on the first install. Copy it into a Vaultwarden item:

```bash
kubectl get secret -n monitoring uptime-kuma-admin -o jsonpath='{.data.password}' | base64 -d | pbcopy
```

**Do not change it on the web page.** The operator and Prometheus log in with the same password.

## Adding a Service

Give it a [`HomeService`](../homecloud-operator/README.md#homeservice) with a `check`. For something without a page, such as a DNS server or a Pi, add it to `checks` in [`values.yaml`](./values.yaml).

The operator applies it within seconds, without a restart. Changes made on the web page to one of these are overwritten. Monitors you add there yourself are left alone.

## Alerts

[ntfy](../ntfy/README.md) sends alerts to your phone. Prometheus sends most of them, so Uptime Kuma only reports when Prometheus itself is down. To get one for another service too, set `alert: true` in its `check`.

During a [`MaintenanceWindow`](../homecloud-operator/README.md#maintenancewindow) for the Pi with its volume, such a check is paused. One that you paused on the web page stays paused.

## Storage

The history is on the microSD card of the node it runs on. `helm uninstall` deletes it, but keeps the password. The monitors come back by themselves.

## Troubleshooting

```bash
kubectl logs -n monitoring deploy/uptime-kuma
```

If a check is missing, `kubectl describe homeservice -n <namespace> <name>` says why.
