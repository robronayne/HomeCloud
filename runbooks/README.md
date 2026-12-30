# Runbooks

What to do when something asks for it. The alerts on your phone link here.

| When something is wrong | |
|---|---|
| [Getting the passwords back](./vaultwarden-restore.md) | Vaultwarden is gone or damaged |
| [Wrong passwords on a page](./failed-logins.md) | Someone, or an app, keeps failing to log in |
| [A disk that fails](./disk-health.md) | An alert about a microSD card, the SSD, or damaged files |
| [Replacing a microSD card](./replace-card.md) | A card is broken, or about to be |
| [Monthly patching](./monthly-patching.md) | It stopped halfway, or you want to do it now |
| [Replacing the AWS keys](./aws-keys.md) | One leaked. They never expire, so there is no reminder |

| When a date comes up | How often | What happens if you forget |
|---|---|---|
| [ProtonVPN keys](./vpn-keys.md) | Yearly | Scrapers and phone alerts, or downloads, stop |
| [Kubernetes certificates](./kubernetes-certificates.md) | Yearly | `kubectl` stops working on your Mac |
| [Tailscale sign-ins and keys](./tailscale.md) | Every 180 days, for a device that expires | That device loses every service |
| [What nothing updates](./manual-updates.md) | Every 3 months | Flux, the security services and the locked versions fall behind |
| [Restore drill](./restore-drill.md) | Twice a year | You find out during a disaster that a restore does not work |

## The Dates

Each one is an [`ExpiringCredential`](../cluster/helm/homecloud-operator/README.md#expiringcredential) in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml), and sends an alert ahead of time. To see them all:

```bash
kubectl get expiringcredentials -A
```

- **Keys in Vaultwarden** start their year again by themselves when you save a new one
- **Everything else has an `expires` date.** After doing it, change that date and push to `main`, or the alert stays
