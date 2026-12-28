# Gluetun Helm Chart

Sends outbound cluster traffic through ProtonVPN, using the same [gluetun](https://github.com/passteque/gluetun) image as the [VM media stack](../../../vm/movies/README.md).

## How It Works

On the VM, qBittorrent shares gluetun's network. Here, one gluetun pod holds the VPN connection and offers an HTTP proxy that the whole cluster shares:

```
Argo jobs, Grafana ──► gluetun.vpn.svc.cluster.local:8888 ──► ProtonVPN ──► internet
        │
        └── direct to internet: blocked by NetworkPolicy
```

- **Proxy**: clients set `HTTP_PROXY`, `HTTPS_PROXY`, and `NO_PROXY`. The proxy looks up site names itself, over the VPN.
- **Lockdown**: a NetworkPolicy in `apps`, `argo`, `monitoring`, `storage`, `vault`, and `external-secrets` allows only the cluster and the Pis.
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
4. Note the expiry date, since the VPN stops working when the configuration expires

### 2. Create the Secret

Do this by hand only on a new cluster. Once [cluster-secrets](../cluster-secrets/README.md) is installed, the key comes from the `protonvpn-wireguard` item in Vaultwarden.

The prompt keeps the key out of your shell history:

```bash
kubectl create namespace vpn
printf "WireGuard private key: "; read -rs WG_KEY; echo
printf %s "$WG_KEY" | kubectl create secret generic protonvpn -n vpn \
  --from-file=wireguard-private-key=/dev/stdin
unset WG_KEY
```

### 3. Deploy

The lockdown namespaces must exist, so create any that are missing: `kubectl create namespace apps`, `kubectl create namespace vault`, and `kubectl create namespace external-secrets`.

Run these from `cluster/`. The first install leaves the lockdown off, so the hourly jobs keep working until the proxy is proven:

```bash
# Start the VPN and wait for it to connect
helm upgrade --install gluetun ./helm/gluetun -n vpn --set egressLockdown.enabled=false
kubectl rollout status -n vpn deploy/gluetun --timeout=3m

# Point clients at the proxy
helm upgrade argo-workflows ./helm/argo-workflows -n argo
helm upgrade grafana ./helm/grafana -n monitoring

# Block direct internet access
helm upgrade gluetun ./helm/gluetun -n vpn --set egressLockdown.enabled=true
```

## Verification

Through the proxy, this should print a ProtonVPN address and not your home one:

```bash
kubectl run vpn-test -n argo --rm -i --restart=Never --image=curlimages/curl -- \
  -s -m 20 -x http://gluetun.vpn.svc.cluster.local:8888 https://ipinfo.io/ip
```

Without the proxy, this should time out:

```bash
kubectl run direct-test -n argo --rm -i --restart=Never --image=curlimages/curl -- \
  -sS -m 10 https://ipinfo.io/ip
```

## Adding a Workload

1. Set the three proxy variables, as in [`hourly.yaml`](../argo-workflows/templates/workflows/hourly.yaml)
2. Add its namespace to `egressLockdown.namespaces`

## Replacing the Key

The current key expires on **December 26, 2027**. After that the VPN stops, and so do the scrapers.

1. Create a new configuration as in [step 1](#1-get-the-wireguard-key)
2. Put the new key in the `protonvpn-wireguard` item in Vaultwarden, and [sync it](../cluster-secrets/README.md#changing-a-secret)
3. Run `kubectl rollout restart -n vpn deploy/gluetun`
4. Update the date above, and in `expiryReminders` in the [Prometheus values](../prometheus/values.yaml). Then upgrade Prometheus, which reminds you 30 days ahead

## Troubleshooting

```bash
kubectl logs -n vpn deploy/gluetun
```

- **Pod never becomes ready**: the key is wrong or expired. See [Replacing the Key](#replacing-the-key)
- **Jobs fail with `ProxyError`**: the VPN is down. Check the gluetun pod
