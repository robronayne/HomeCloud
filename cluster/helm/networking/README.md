# Networking Helm Chart

Gives every service and machine one name that works at home and away, on any router:

| Name | What it is |
|---|---|
| `https://vaultwarden.homecloud.internal` | Password manager |
| `https://grafana.homecloud.internal` | Dashboards |
| `https://prometheus.homecloud.internal` | Metrics. No login |
| `https://garage.homecloud.internal` | S3 storage API |
| `https://filebrowser.homecloud.internal` | Uploads and downloads files from a web page |
| `https://syncthing.homecloud.internal` | Keeps folders in sync between devices |
| `master`, `worker1`–`worker3`, `postgres` + `.homecloud.internal` | The Pis |

## How It Works

```
Your Mac ──► Tailscale ──► tailscale pod ──┬─► 10.43.0.10  CoreDNS: what is grafana.homecloud.internal?
(anywhere)   (encrypted)                   ├─► 10.43.0.80  Traefik ──► Grafana, Vaultwarden, ...
                                           └─► 10.77.0.x   the Pis: SSH, Kubernetes API, PostgreSQL
```

- **One pod** connects the cluster to your [Tailscale](https://tailscale.com/) network (tailnet). It needs no root access and no open router ports.
- **None of these addresses come from the router**, so a new router changes nothing. The `10.77.0.x` ones are set by [Ansible](../../ansible/README.md#moving-or-unplugging-the-pis).
- **CoreDNS and Traefik** already ship with k3s. This chart only configures them.
- **One certificate** covers every `*.homecloud.internal` name.

**Leave Tailscale on at home too.** It is what makes the names work. On the same network it connects straight to the cluster, not through the internet.

## Installation

The Pis need their fixed addresses first, from `deploy_fixed_ip.yaml` and `deploy_kubernetes.yaml`. Run these from `cluster/`.

### 1. Prepare Your Tailnet

In the [Tailscale admin console](https://login.tailscale.com/admin):

1. **Access controls → JSON editor**: paste these after the first `{`, keeping what is already there. They let the pod share its addresses without asking you each time:

   ```json
   "tagOwners": {"tag:homecloud": ["autogroup:admin"]},
   "autoApprovers": {
     "routes": {
       "10.43.0.10/32": ["tag:homecloud"],
       "10.43.0.80/32": ["tag:homecloud"],
       "10.77.0.0/24": ["tag:homecloud"]
     }
   },
   ```

2. **DNS → Add nameserver → Custom**: enter `10.43.0.10`, turn on **Restrict to domain**, and enter `homecloud.internal`
3. **Settings → Keys → Generate auth key**: turn on **Tags** and choose `tag:homecloud`. Leave **Reusable** off. The tag also keeps the pod's login from expiring

### 2. Deploy

If [cluster-secrets](../cluster-secrets/README.md) is running, save the key as the password of a `tailscale-auth-key` item in Vaultwarden, and [sync it](../cluster-secrets/README.md#changing-a-secret). On a brand new cluster Vaultwarden is not there yet, so create the secret by hand. The prompt keeps the key out of your shell history:

```bash
kubectl create namespace networking
kubectl create namespace vault
printf "Tailscale auth key: "; read -rs TS_KEY; echo
printf %s "$TS_KEY" | kubectl create secret generic tailscale-auth -n networking --from-file=authkey=/dev/stdin
unset TS_KEY
```

Then install the chart:

```bash
helm upgrade --install networking ./helm/networking -n networking
kubectl rollout status -n networking deploy/networking-tailscale
```

The key is used once. After that the pod keeps its own login in the cluster.

### 3. Set Up Your Mac

Install Tailscale and sign in. Then trust the certificate. macOS asks for your password:

```bash
kubectl get secret networking-tls -n networking -o jsonpath='{.data.ca\.crt}' | base64 -d > /tmp/homecloud-ca.crt
security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db /tmp/homecloud-ca.crt
```

Point `kubectl` at the name that works everywhere:

```bash
kubectl config set-cluster default --server=https://master.homecloud.internal:6443
```

If Tailscale is ever down, this still works at home: `kubectl --server https://master.local:6443 get nodes`

### 4. Check It

```bash
curl -I https://grafana.homecloud.internal
kubectl get nodes
```

Then try it from a phone hotspot.

## Other Devices

- **Phones and other computers**: install Tailscale, sign in, and trust the same `homecloud-ca.crt`
- **Windows VM**: install Tailscale on Windows itself, not in the cluster. It then keeps its name and address even when the cluster is off. In the admin console, name it `windows` and choose **Disable key expiry**. In the app, turn on **Run unattended** so it connects before anyone signs in

## Adding a Service

Give it an Ingress with a host under `homecloud.internal`, like [Grafana's](../grafana/templates/ingress.yaml). DNS and HTTPS already work for any name.

## Renewing the Certificate

It lasts 820 days from install. To replace it, delete the secret, upgrade, and trust the new certificate as in step 3:

```bash
kubectl delete secret networking-tls -n networking
helm upgrade networking ./helm/networking -n networking
kubectl rollout restart -n vault deploy/cluster-secrets
```

## Troubleshooting

```bash
kubectl logs -n networking deploy/networking-tailscale
nslookup grafana.homecloud.internal 100.100.100.100
```

- **Pod never becomes ready**: the auth key is wrong or expired. Create a new one, update it in Vaultwarden, [sync it](../cluster-secrets/README.md#changing-a-secret), and restart the pod
- **Names do not resolve**: check the DNS entry in step 1, and that the pod's routes are approved under **Machines** in the admin console
- **Names fail only while another VPN is on**: some VPN apps, such as ProtonVPN, take over DNS or block other VPNs. Turn it off to confirm
- **The cluster is down**: remote access goes through the cluster, so it is down too. At home, `ssh pi@master.local` still works
- **`404 page not found`**: the name works, but no service has an Ingress for it

## Notes

- Traffic from this pod uses your home connection, not the [ProtonVPN gateway](../gluetun/README.md)
- [Headscale](https://headscale.net/) is an open source replacement for Tailscale's own servers. It needs a public server to run on. To use it, set `tailscale.extraArgs` to `--login-server=<url>`
