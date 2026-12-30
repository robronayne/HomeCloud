# Runbooks

What to do when something asks for it. The alerts on your phone link here.

| When something is wrong | |
|---|---|
| [Getting the passwords back](./vaultwarden-restore.md) | Vaultwarden is gone or damaged |
| [Wrong passwords on a page](./failed-logins.md) | Someone, or an app, keeps failing to log in |

| When a date comes up | How often | What happens if you forget |
|---|---|---|
| [ProtonVPN keys](./vpn-keys.md) | Yearly | Scrapers and phone alerts, or downloads, stop |
| [Kubernetes certificates](./kubernetes-certificates.md) | Yearly | `kubectl` stops working on your Mac |
| [AWS keys for the backups](./aws-keys.md) | Yearly | Nothing stops, but the keys never change |
| [Tailscale sign-ins and keys](./tailscale.md) | Every 180 days, for a device that expires | That device loses every service |
| [What nothing updates](./manual-updates.md) | Every 3 months | Flux, the security services and the locked versions fall behind |
| [Restore drill](./restore-drill.md) | Twice a year | You find out during a disaster that a restore does not work |
| [Break-glass sheet](./break-glass.md) | Yearly | The paper that opens the backups is out of date when you need it |

## The Dates

Each one is an [`ExpiringCredential`](../cluster/helm/homecloud-operator/README.md#expiringcredential) in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml), and sends an alert ahead of time. To see them all:

```bash
kubectl get expiringcredentials -A
```

- **Keys in Vaultwarden** start their year again by themselves when you save a new one
- **Everything else has an `expires` date.** After doing it, change that date and push to `main`, or the alert stays
