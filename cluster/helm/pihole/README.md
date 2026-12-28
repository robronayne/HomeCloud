# Pi-hole Helm Chart

[Pi-hole](https://pi-hole.net/) is a DNS server that blocks ads and trackers, by refusing to look up the sites they come from. Any device on the home network can use it, with or without Tailscale.

```
Mac or phone ──► port 53 on any Pi ──► Pi-hole ──┬─► ad or tracker: blocked
(home Wi-Fi)                                     └─► anything else: Quad9 or Cloudflare
```

Only devices you set up use it. If the cluster is down, those devices cannot look up any site until you [switch them back](#turning-it-off), and everything else at home is unaffected.

## Installation

Run these from `cluster/`, after [cluster-secrets](../cluster-secrets/README.md).

### 1. Set the Password

In Vaultwarden, add a Login item named `pihole-login` to the shared collection, with the password you want for the web page. Then:

```bash
kubectl create namespace dns
helm upgrade cluster-secrets ./helm/cluster-secrets -n vault
kubectl get externalsecret -n dns
```

It should show `SecretSynced`, which can take a few minutes. The [Glance](../glance/README.md) home page uses the same password, so restart both after changing it.

### 2. Deploy

```bash
helm upgrade --install pihole ./helm/pihole -n dns
kubectl rollout status -n dns deploy/pihole
```

The web page is at **https://pihole.homecloud.internal/admin**. It needs Tailscale, like the other services.

## Setting Up Devices

### 1. Find Two of the Pis' Home Addresses

Every Pi answers, so use two in case one is off:

```bash
for pi in worker1 worker2; do ssh pi@$pi.local hostname -I; done
```

Use the address from your router, usually `192.168.x.x`. The `10.77.0.x` one works only between the Pis and over Tailscale.

The router can change these addresses. To stop that, reserve them in its settings. On an AT&T gateway this is **Home Network → IP Allocation**. After a move to a new router, find the new addresses and set the devices up again.

### 2. Mac

macOS uses one DNS setting for every Wi-Fi network, and Pi-hole can only be reached at home. So make a separate network location for home:

```bash
sudo networksetup -createlocation Home populate
sudo networksetup -switchtolocation Home
sudo networksetup -setdnsservers Wi-Fi <first address> <second address>
```

Switch with **Apple menu → Location**: `Home` at home, `Automatic` everywhere else.

Do not add another DNS server such as `1.1.1.1` as a spare. The Mac may use it at any time, which lets ads through.

### 3. iPhone

**Settings → Wi-Fi → ⓘ beside your network → Configure DNS → Manual**. Remove what is there and add the two addresses. This applies only to that network, so there is nothing to switch when you leave.

### 4. Check It

```bash
dig +short doubleclick.net
```

`0.0.0.0` means it is blocked.

## If Ads Still Appear

- **The browser skips it**: turn off "secure DNS" or "DNS over HTTPS" in its settings. Firefox may have it on by default
- **iCloud Private Relay skips it**: turn it off for your home network
- **YouTube and some apps**: their ads come from the same place as the content, so Pi-hole cannot block them. Use a browser extension such as uBlock Origin as well

## If a Site Breaks

Find the blocked name in the web page under **Query Log**, and choose **Allow**.

## Turning It Off

- **For a few minutes**: **Disable Blocking** in the web page
- **On a Mac**: switch the location to `Automatic`
- **On an iPhone**: set **Configure DNS** back to **Automatic**

## Notes

- The query log shows the Pis' addresses instead of each device's, because k3s passes the queries on
- Block lists update once a week
- `helm uninstall` deletes the volume, with the query history and any lists or allowed sites you added
- Never forward port 53 on the router. Strangers would use it to attack others
