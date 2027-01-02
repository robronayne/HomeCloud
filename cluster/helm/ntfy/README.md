# ntfy Helm Chart

[ntfy](https://ntfy.sh/) sends alerts from the cluster to your phone. Its web page is **https://ntfy.homecloud.internal**.

```
Prometheus ──► Alertmanager ──┐
Uptime Kuma ──────────────────┴─► ntfy ──► ntfy.sh ──► Apple ──► iPhone
                                    ▲     ("wake up")               │
                                    └── reads the message, over Tailscale
```

## What You Get Alerts For

| Alert | When | Repeats |
|---|---|---|
| A Pi is down | No answer for 3 minutes. All five Pis | Every hour |
| Kubernetes is not working on a Pi | 5 minutes, while the Pi itself is on | Every hour |
| A Pi is too hot | Over 75°C for 2 minutes | Every hour |
| A disk is failing, missing, or read-only | Within minutes, see [the steps](../../ansible/roles/disk_health/README.md) | Every hour |
| A disk has errors, or files are damaged | After the check that finds it | Every 3 days |
| A backup failed, or has not worked for 36 hours | See [Backups](../../../backups/README.md) | Every 3 days |
| A backup could not be restored | After the monthly test | Every 3 days |
| The monthly patching failed, or a machine was not updated for 40 days | See [the steps](../patching/monthly-patching.md) | Every 3 days |
| The VM does not hear the [heartbeat](../../../vm/README.md#heartbeat) | For 40 minutes | Every 3 days |
| A certificate did not renew | Under 21 days left. They normally renew at 30 | Every 3 days |
| Falco sees something suspicious | Right away, see [Falco](../falco/README.md#when-you-get-an-alert) | Every hour, or every 3 days for a warning |
| Falco, Cilium or Kyverno is not running | 20 minutes | Every 3 days |
| A disk is almost full | Over 85% for 15 minutes. The Pis, the SSD, the VM, and the media drive | Every 3 days |
| Updating the VM failed | Right away, see [Updates](../../../vm/README.md#updates) | Every 3 days |
| 5 wrong passwords on a page | Within 10 minutes, from one address | Every 3 days |
| Something floods the logs | Over 500 MB in 6 hours | Every 3 days |
| Old logs are not being deleted | For a day | Every 3 days |
| A password or key on your list expires, such as both ProtonVPN keys | Under 30 days left | Every 3 days |
| It cannot tell when a key expires | No date from Vaultwarden for a day | Every 3 days |
| A new key does not work | 5 minutes after it was replaced | Every 3 days |
| A pod can get around the VPN | Within minutes of the [test](../homecloud-operator/README.md#vpnegress) that finds it | Every hour |
| The VPN lockdown was not tested | For a day | Every 3 days |
| A volume is too large, or its service was stopped | See [VolumeBudget](../homecloud-operator/README.md#volumebudget) | Every 3 days, or every hour once it is stopped |
| A service is not set up completely | For 30 minutes | Every 3 days |
| The HomeCloud operator is down | 15 minutes | Every 3 days |
| A chore is due, such as the [restore drill](../../../backups/restore-drill.md) | Ahead of time, see [the dates](../../../README.md#when-something-is-wrong) | Every 3 days |
| Handrail is down, or cannot reach its database | 15 or 30 minutes | Every 3 days |
| Prometheus is down | After 3 failed checks, from Uptime Kuma. Prometheus sends all the others | Once |

Tapping a message opens [Handrail](../../handrail/README.md), which looks for the cause and offers the repair. You also get a message when each one is over. To silence a Pi while you work on it, open a [`MaintenanceWindow`](../homecloud-operator/README.md#maintenancewindow). The alerts are in [`alerts.yaml`](../prometheus/files/alerts.yaml), and the keys are in the [cluster-secrets values](../cluster-secrets/values.yaml).

**What it cannot tell you:** when the whole cluster is down, nothing here is left to send an alert. The [VM does that](../../../vm/README.md#heartbeat), through a topic of its own that you subscribe to once. If the power or internet at home goes out, neither can.

## Installation

Needs [networking](../networking/README.md). Run these from `cluster/`:

```bash
helm upgrade --install ntfy ./helm/ntfy -n monitoring
kubectl rollout restart -n monitoring deploy/uptime-kuma   # Only if it was installed first
```

The logins are generated on the first install. Copy the phone's password into a Vaultwarden item. The username is `phone`:

```bash
kubectl get secret -n monitoring ntfy-login -o jsonpath='{.data.password}' | base64 -d | pbcopy
```

## Setting Up an iPhone

1. Set up [Tailscale and the certificate](../networking/README.md#other-devices). In Safari, https://ntfy.homecloud.internal should open without a warning
2. In the Tailscale app's settings, turn on **VPN On Demand**, so that it is on when an alert arrives
3. Install **ntfy** from the App Store, and allow notifications
4. In ntfy, open **Settings**:
   - **Default server**: `https://ntfy.homecloud.internal`, exactly like this, with no `/` at the end
   - **Users → Add user**: the same address, `phone`, and the password
5. Under **Subscriptions**, tap **+** and enter `homecloud`

Then send yourself a test:

```bash
TOKEN=$(kubectl get secret -n monitoring ntfy-login -o jsonpath='{.data.token}' | base64 -d)
curl -H "Authorization: Bearer $TOKEN" -H "Title: Test" -d "It works" https://ntfy.homecloud.internal/homecloud
```

## Privacy

Apple only accepts pushes from the maker of the app, so ntfy.sh has to wake the phone. It gets a scrambled topic name and a message number, and sees the address of your home. The message itself never leaves your network.

## Troubleshooting

```bash
kubectl logs -n monitoring deploy/ntfy
kubectl logs -n monitoring deploy/alertmanager
```

- **The notification only says "New message"**: the phone could not reach the cluster, for example because another VPN was on. Turn on Tailscale, open ntfy, and pull down on the list. The app does not check for missed messages by itself when you switch back to it
- **Messages only appear when you open the app**: the default server does not match exactly. Fix it, then remove the subscription and add it again
- **No banner, but the message is there when you pull down**: the push did not reach the phone. Check that notifications are allowed for ntfy, restart the phone, and add the subscription again
- **`Unable to publish poll request`** in the log: ntfy.sh could not be reached. Check the internet connection of the house, and that ntfy is under `directInternet` in the [operator's values](../homecloud-operator/values.yaml)

Messages are kept for 3 days, and are lost if the pod restarts.
