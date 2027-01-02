# ntfy Helm Chart

[ntfy](https://ntfy.sh/) sends alerts from the cluster to your phone. Its web page is **https://ntfy.homecloud.internal**.

```
Prometheus ──► Alertmanager ──┐
Uptime Kuma ──────────────────┴─► ntfy ──► ntfy.sh ──► Apple ──► iPhone
                                    ▲     ("wake up")               │
                                    └── reads the message, over Tailscale
```

## What You Get Alerts For

| Alert | When | Priority |
|---|---|---|
| A Pi is down | No answer for 3 minutes. All five Pis | P1 |
| Kubernetes is not working on a Pi | 5 minutes, while the Pi itself is on | P1 |
| A Pi is too hot | Over 75°C for 2 minutes | P1 |
| A disk is failing, missing, or read-only | Within minutes, see [the steps](../../ansible/roles/disk_health/README.md) | P1 |
| A disk has errors, or files are damaged | After the check that finds it | P2 |
| A backup failed, or has not worked for 36 hours | See [Backups](../../../backups/README.md) | P3 if it failed, P2 after 36 hours |
| A backup could not be restored | After the monthly test | P2 |
| The monthly patching failed, or a machine was not updated for 40 days | See [the steps](../patching/monthly-patching.md) | P2, or P3 if it is late |
| The VM does not hear the [heartbeat](../../../vm/README.md#heartbeat) | For 40 minutes | P2 |
| A certificate did not renew | Under 21 days left. They normally renew at 30 | P2 |
| Falco sees something suspicious | Right away, see [Falco](../falco/README.md#when-you-get-an-alert) | P1, or P2 for a warning |
| Falco, Cilium or Kyverno is not running | 20 minutes | P2 |
| A disk is almost full | Over 85% for 15 minutes. The Pis, the SSD, the VM, and the media drive | P2 |
| Updating the VM failed | Right away, see [Updates](../../../vm/README.md#updates) | P2 |
| 5 wrong passwords on a page | Within 10 minutes, from one address | P2 |
| Something floods the logs | Over 500 MB in 6 hours | P3 |
| Old logs are not being deleted | For a day | P3 |
| A password or key on your list expires, such as both ProtonVPN keys | Under 30 days left | P3 |
| It cannot tell when a key expires | No date from Vaultwarden for a day | P3 |
| A new key does not work | 5 minutes after it was replaced | P2 |
| A pod can get around the VPN | Within minutes of the [test](../homecloud-operator/README.md#vpnegress) that finds it | P1 |
| The VPN lockdown was not tested | For a day | P3 |
| A volume is too large, or its service was stopped | See [VolumeBudget](../homecloud-operator/README.md#volumebudget) | P3, or P2 once it is stopped |
| A service is not set up completely | For 30 minutes | P3 |
| The HomeCloud operator is down | 15 minutes | P2 |
| A chore is due, such as the [restore drill](../../../backups/restore-drill.md) | Ahead of time, see [the dates](../../../README.md#when-something-is-wrong) | P3 |
| Handrail is down, or cannot reach its database | 15 or 30 minutes | P3 |
| Prometheus is down | After 3 failed checks, from Uptime Kuma. Prometheus sends all the others | P1 |

Uptime Kuma sends the one about Prometheus once, and does not repeat it. To silence a Pi while you work on it, open a [`MaintenanceWindow`](../homecloud-operator/README.md#maintenancewindow). The alerts are in [`alerts.yaml`](../prometheus/files/alerts.yaml), and the keys are in the [cluster-secrets values](../cluster-secrets/values.yaml).

**What it cannot tell you:** when the whole cluster is down, nothing here is left to send an alert. The [VM does that](../../../vm/README.md#heartbeat), through a topic of its own that you subscribe to once. If the power or internet at home goes out, neither can.

## How They Are Written

| | Meaning | Priority in ntfy | Repeats |
|---|---|---|---|
| 🔴 P1 | A machine, data or security is at risk now | 5 | Every hour |
| 🟠 P2 | Something failed, or lost its protection | 4 | Every day |
| 🟡 P3 | Can wait for a few days | 3 | Every 3 days |
| 🟢 Resolved | An alert is over | 2 | Once |
| 🔵 Info | News that is not an alert, such as maintenance | 2 | Once |

- **Title**: the circle and the P1 to P3, as in `🔴 P1 Worker2: / is read-only`. Resolved and info have only the circle. Then what it is about, and what is wrong with it. The title when it is over starts the same way. ntfy and Handrail make its first letter a capital, so an alert can start with a name as it is
- **Message**: what was seen, and what to do next
- **Link**: the incident in [Handrail](../../handrail/README.md), which looks for the cause and offers the repair. Tapping the notification opens it too. Alerts that Handrail does not know, and the one that says Handrail is down, have no link and only say what was seen.

The priority is the label `priority` of the alert, and Handrail shows the same one. The circles, and the P1 to P3 in the title, are only added for ntfy, so never write one in an alert. For Alertmanager, [`homecloud.yml`](files/homecloud.yml) adds them, the link and the number. For Uptime Kuma, [`uptime-kuma.yml`](files/uptime-kuma.yml) writes the whole message: P1 for Prometheus, and P2 for any other service with `alert: true`. The others follow the same table in their own code: the [operator](../../operator/internal/notify/notify.go), the [heartbeat of the VM](../../../vm/ansible/roles/heartbeat/files/homecloud-heartbeat.py), and the [family page](../../handrail/app/services/ntfy.rb) of Handrail.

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
