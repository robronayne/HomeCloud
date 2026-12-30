# Networking Helm Chart

Gives every service and machine one name that works at home and away, on any router:

| Name | What it is |
|---|---|
| `https://glance.homecloud.internal` | Home page, with the health of everything. No login |
| `https://vaultwarden.homecloud.internal` | Password manager |
| `https://grafana.homecloud.internal` | Dashboards |
| `https://prometheus.homecloud.internal` | Metrics. No login |
| `https://uptime-kuma.homecloud.internal` | Checks that every service is up |
| `https://ntfy.homecloud.internal` | Sends alerts to your phone |
| `https://loki.homecloud.internal` | Accepts logs from the PostgreSQL Pi. Nothing to open |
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
- **One certificate** covers every `*.homecloud.internal` name. [cert-manager](https://cert-manager.io/) renews it, see [Certificates](#certificates).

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

Install cert-manager, which creates and renews the certificates, and trust-manager, which copies the CA to pods that need it:

```bash
helm repo add jetstack https://charts.jetstack.io
helm upgrade --install cert-manager jetstack/cert-manager --version v1.22.0 \
  -n cert-manager --create-namespace --set crds.enabled=true --wait
helm upgrade --install trust-manager jetstack/trust-manager --version v0.26.0 \
  -n cert-manager --set defaultPackage.enabled=false --wait
```

Then install the chart:

```bash
helm upgrade --install networking ./helm/networking -n networking
kubectl rollout status -n networking deploy/networking-tailscale
kubectl get certificate -A
```

Every certificate should show `True`. The key is used once. After that the pod keeps its own login in the cluster.

### 3. Set Up Your Mac

Install Tailscale and sign in. Then trust the CA. macOS asks for your password:

```bash
./boot/trust_ca.sh
```

**You do this once per device.** Renewed certificates are trusted without doing anything.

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

Each one needs Tailscale, signed in, and the CA file that `trust_ca.sh` saves to `~/.homecloud/homecloud-ca.crt`. It holds no secrets, so it is safe to send.

- **iPhone or iPad**: AirDrop the file to it. Install it under **Settings → General → VPN & Device Management**, then turn it on under **Settings → General → About → Certificate Trust Settings**. It is not trusted until you do both
- **Windows**: `certutil -addstore -user Root homecloud-ca.crt`
- **Firefox**: if it still warns, import the file under **Settings → Privacy & Security → View Certificates → Authorities**
- **WSL VM**: it runs its own Tailscale, set up by [Ansible](../../../vm/README.md#names-and-remote-access), and joins as the device `vm` with the tag `tag:homecloud`. Its names, such as `emby.homecloud.internal`, point straight at it and not at Traefik. Set `vm.address` in `values.yaml` to what `tailscale ip -4` prints on the VM, and list each service under `vm.services`. They use `http://`. One that browsers only run over `https`, such as Actual, goes under `vm.httpsServices` instead: its name points at Traefik, which has the certificate and passes it on to the VM

## Adding a Service

Give it an Ingress with a host under `homecloud.internal`, like [Grafana's](../grafana/templates/ingress.yaml). DNS and HTTPS already work for any name.

To see it on the home page and check that it is up, add it to [Glance](../glance/README.md#changing-the-page) and [Uptime Kuma](../uptime-kuma/README.md#adding-a-service). Its logs are collected without any setup.

## Reaching the VM from the Cluster

Pods are not on the tailnet, so they cannot reach the WSL VM by themselves. The `vm-forward` container in the Tailscale pod passes on the ports in `vm.ports`, and nothing else:

```
Prometheus, Uptime Kuma, Portainer ──► vm.networking.svc.cluster.local ──► Tailscale ──► VM
```

It logs a line when a port stops answering: `kubectl logs -n networking deploy/networking-tailscale -c vm-forward`

## Tailscale Logins That Expire

The cluster's own login never expires, because of its tag. Each phone and computer has to sign in again every 180 days. To stop it for a device, open **Machines** in the admin console and choose **⋯ → Disable key expiry**.

## Seeing the Traffic

The **Network - Traffic** dashboard in Grafana shows both of these:

- **Web requests**: Traefik logs each one, with the address, browser, page, and status. What comes after `?` in an address is left out, since it can hold secrets
- **Tailscale devices**: the `metrics` container in the Tailscale pod reports each device's address, traffic, and whether it is online

### Seeing Which Device It Is

By default, all Tailscale devices reach Traefik through the same pod and share its address in the request log. The [alert about wrong passwords](../../../runbooks/failed-logins.md) then cannot name the device.

The Tailscale pod also answers on its own Tailscale address, and there it tells Traefik which device is asking. To make your devices use that address:

1. Check that it works from your Mac. This should print `200` or `302`:

   ```bash
   kubectl exec -n networking deploy/networking-tailscale -c tailscale -- tailscale --socket=/tmp/tailscaled.sock ip -4
   curl -so /dev/null -w '%{http_code}\n' --resolve grafana.homecloud.internal:443:<that address> https://grafana.homecloud.internal
   ```

2. Set `tailscale.address` in [`values.yaml`](./values.yaml) to that address, and push to `main`
3. Open a page, and look for your device's address under **Who Sends Web Requests**

Pods cannot reach that address, so they still get the old one. To go back, empty the value. The address stays the same unless you delete the pod's login. If it does change, `kubectl` and SSH still work, since they do not use it.

A line for `homecloud.internal` in `/etc/hosts` on a computer goes around all of this.

## Certificates

| | Lasts | Renewed | Trusted by devices |
|---|---|---|---|
| `homecloud-ca`, in `cert-manager` | 10 years | After 9 years, with the same key | Yes, added once |
| `homecloud-tls`, in `networking` | 90 days | 30 days early | Through the CA |

Traefik loads a renewed certificate without a restart. To check on them:

```bash
kubectl get certificate -A
```

**The CA key is in the cluster**, in the `homecloud-ca` secret, because renewing needs it. The CA only works for `homecloud.internal` names, so a stolen key cannot fake your bank's website.

`helm uninstall` keeps the CA. Deleting the `homecloud-ca` secret or the `cert-manager` namespace creates a new one, and every device has to trust it again. Whatever uses the CA then needs a restart, and the PostgreSQL Pi needs the new file:

```bash
kubectl rollout restart -n vault deploy/cluster-secrets
kubectl rollout restart -n monitoring deploy/uptime-kuma
(cd ansible && ansible-playbook playbooks/deploy_fluent_bit.yaml)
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
