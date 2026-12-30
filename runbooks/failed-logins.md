# Wrong Passwords on a Page

For the alert **5 wrong passwords on grafana**, or another page. It means someone entered at least 5 wrong passwords within 10 minutes, from one address. Nothing is blocked. That is up to you.

All pages are only reachable over Tailscale or from your home network, so it is one of your devices, someone you shared access with, or someone who got hold of a device.

## Was It You?

A forgotten password, or an app that still has an old one saved, causes the same alert. If that explains it, there is nothing to do. The alert goes away 10 minutes after the last attempt.

## Which Device Is It?

| The alert says | It is |
|---|---|
| `100.x.y.z` | A Tailscale device. Search for the address on [Machines](https://login.tailscale.com/admin/machines) |
| `10.42.x.x`, `10.43.x.x` or `10.77.x.x` | Something in the cluster. Before the [address switch](../cluster/helm/networking/README.md#seeing-which-device-it-is) is on, also every Tailscale device |
| `10.78.x.x` | Something on the VM, or a device at home that skips Tailscale, such as a TV with Emby. Windows passes those on without their address |
| `192.168.x.x` | A device on your home network. The router lists them |

To see what else the address did, search in Grafana under **Explore → Loki**:

```
{service="traefik", job="access"} |= "100.76.204.83"
```

## Remove the Device

1. On **https://login.tailscale.com/admin/machines**, find the address and choose **⋯ → Remove**. It loses access to everything within seconds, wherever it is
2. If you did not expect it at all, also change the password of the account you sign in to Tailscale with, and look for other devices you do not know
3. See whether it got in. In Grafana, search for the address together with the page, and look for a login that worked: `"DownstreamStatus":200` after the failed ones
4. If it did, change the password of that page. For Vaultwarden, change the master password and the passwords that are in it

## Let It Back In

- **A device you removed**: open Tailscale on it and sign in again. It gets a new address
- **qBittorrent** blocks an address by itself after 5 wrong passwords, for an hour. To end it sooner, on the VM: `docker restart qbittorrent`
- **Vaultwarden** refuses more attempts for about a minute by itself. Wait

## What It Does Not See

- Which device it is, when it uses Emby from the home network without Tailscale
- Slow guessing, with fewer than 5 attempts in 10 minutes
- SSH, which does not go through any page
- Pages without a login of their own, such as Glance
