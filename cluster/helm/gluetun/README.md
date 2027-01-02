# Gluetun Helm Chart

Sends what visits the open web through ProtonVPN, using [gluetun](https://github.com/passteque/gluetun).

## How It Works

One gluetun pod holds the VPN connection and offers an HTTP proxy:

```
Scrapers, icons of Vaultwarden ──► gluetun.vpn.svc.cluster.local:8888 ──► ProtonVPN ──► internet
ntfy, backups, and a few more  ──► HTTPS over the home connection ──────────────────► internet
Everything else                ──► blocked by NetworkPolicy
```

| Goes through the VPN | Why |
|---|---|
| The scrapers | They read websites every hour |
| The website icons of Vaultwarden | They come from every site in the vault, and those sites would see your address |

What talks to a few known services goes out directly, so that alerts and backups work without the VPN: ntfy, Handrail, Grafana, Portainer, Cluster Secrets and the Vaultwarden backup. The list is `directInternet` in the [operator's values](../homecloud-operator/values.yaml).

On the VM, only [searches and downloads](../../../vm/movies/README.md#what-goes-through-the-vpn) use a VPN, with a connection of their own.

- **Proxy**: pods take the proxy settings from the ConfigMap `vpn-proxy`. The proxy looks up site names itself, over the VPN.
- **Lockdown**: [homecloud-operator](../homecloud-operator/README.md#vpnegress) keeps every other pod in those namespaces from reaching the internet directly, and tests it every 6 hours.
- **Kill switch**: if the VPN drops, requests fail. They never fall back to the home connection.

### Not Covered

- Traffic from the Pis themselves: image pulls, `apt`, NTP, and the k3s installer
- `networking`: Tailscale makes its own encrypted connection
- `kube-system`: CoreDNS forwards lookups to the router, and Traefik checks for new versions
- Anything that is not HTTP or HTTPS. It is blocked in the locked-down namespaces

## Installation

### 1. Get the WireGuard Key

The key is separate from the OpenVPN login used on the VM.

1. Sign in at https://account.proton.me/u/0/vpn/WireGuard
2. Create a configuration for platform **GNU/Linux** and leave the other options as they are. Gluetun picks its own server, so any will do
3. Copy the `PrivateKey` value from the `[Interface]` section. Proton shows it only once
4. Save it in Vaultwarden the same day. The VPN stops when the configuration expires after a year, and you are [reminded](../homecloud-operator/README.md#expiringcredential) 30 days before

### 2. Create the Secret

Do this by hand only on a new cluster. Once [cluster-secrets](../cluster-secrets/README.md) is installed, the key comes from the `protonvpn-wireguard-cluster` item in Vaultwarden.

The prompt keeps the key out of your shell history:

```bash
kubectl create namespace vpn
printf "WireGuard private key: "; read -rs WG_KEY; echo
printf %s "$WG_KEY" | kubectl create secret generic protonvpn -n vpn \
  --from-file=wireguard-private-key=/dev/stdin
unset WG_KEY
```

### 3. Deploy

Run this from `cluster/`:

```bash
helm upgrade --install gluetun ./helm/gluetun -n vpn
kubectl rollout status -n vpn deploy/gluetun --timeout=3m
```

## Verification

Through the proxy, this should print a ProtonVPN address and not your home one:

```bash
kubectl run vpn-test -n argo --rm -i --restart=Never --image=curlimages/curl:8.18.0 -- \
  -s -m 20 -x http://gluetun.vpn.svc.cluster.local:8888 https://ipinfo.io/ip
```

Every namespace here should be `Safe`, which means that a pod that is not on the list cannot get out without the proxy:

```bash
kubectl get vpnegress -A
```

## Adding a Workload

If it visits websites:

1. Add `envFrom` with the ConfigMap `vpn-proxy`, as in [`hourly.yaml`](../argo-workflows/templates/workflows/hourly.yaml)
2. For a new namespace, add it to `vpnEgress.namespaces` in the [operator's values](../homecloud-operator/values.yaml)

If it needs only a few known services, add it to `directInternet` there instead. If it needs no internet, do nothing.

## Replacing the Key

A key lasts one year. After that the VPN stops, and so do the scrapers. You get an alert 30 days before. See [the steps](vpn-keys.md#cluster).

## Troubleshooting

```bash
kubectl logs -n vpn deploy/gluetun
```

- **Pod never becomes ready**: the key is wrong or expired. See [Replacing the Key](#replacing-the-key)
- **Jobs fail with `ProxyError`**: the VPN is down. Check the gluetun pod
