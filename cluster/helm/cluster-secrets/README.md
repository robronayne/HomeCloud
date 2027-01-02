# Cluster Secrets Helm Chart

Copies secrets from [Vaultwarden](../vaultwarden/README.md) into Kubernetes. The YAML in Git lists which secrets exist and where they come from, never their values.

## How It Works

```
Vaultwarden ──► Bitwarden CLI pod ──► External Secrets ──► Kubernetes secrets
 (values)         (unlocks vault)      (reads values.yaml)    (used by pods)
```

- [External Secrets](https://external-secrets.io/) checks every 15 minutes, and the CLI refreshes from the vault every 2 minutes
- If Vaultwarden is down, the Kubernetes secrets stay as they are
- Pods read most secrets only when they start, so [homecloud-operator](../homecloud-operator/README.md#expiringcredential) restarts them after a change

**The CLI pod can read every item in the account it logs in with.** Use a separate Vaultwarden account for the cluster, not your personal one. A NetworkPolicy lets only External Secrets connect to it.

## Installation

Run these from `cluster/`, after Vaultwarden.

### 1. Create a Cluster Account

While signups are open, create a second Vaultwarden account, such as `cluster@home.arpa`, with its own master password.

### 2. Add the Items

From your own account, create an organization and invite the cluster account to its `Default collection` with **View items** access, not **View items, hidden passwords**. Once it accepts, open **Members** and choose **⋮ → Confirm**, or it will not see anything.

Add these as **Login** items, owned by the organization and in that collection. The names must match exactly:

| Item name | Username | Password |
|---|---|---|
| `protonvpn-wireguard-cluster` | anything | WireGuard private key |
| `protonvpn-wireguard-vm` | anything | WireGuard private key of the VM. Not copied anywhere, only [its age](../homecloud-operator/README.md#expiringcredential) is used |
| `dockerhub-login` | `robronayne` | Docker Hub access token |
| `grafana-login` | `admin` | Grafana admin password |
| `tailscale-auth-key` | anything | Tailscale auth key |
| `pihole-login` | anything | Pi-hole web page password |
| `filebrowser-login` | `admin` | FileBrowser password, at least 12 characters |
| `syncthing-login` | Syncthing web page name | Syncthing web page password |
| `handrail-login` | anything | [Handrail](../../handrail/README.md) web page password, at least 12 characters |
| `handrail-database` | anything | Handrail's PostgreSQL password. After changing it, run `deploy_handrail.yaml` |
| `handrail-tailscale` | OAuth client ID | OAuth client secret. Both from [Tailscale](../../handrail/README.md#tailscale) |
| `aws-vaultwarden-backup` | AWS access key ID | AWS secret access key. Both from [Terraform](../vaultwarden/README.md#setting-up-the-backups) |
| `aws-machines-backup` | AWS access key ID | AWS secret access key. Both from [Terraform](../../../backups/README.md#setting-it-up) |

### 3. Store the Cluster Account's Login

This is the one secret that cannot live in Vaultwarden. In the cluster account, go to **Settings → Security → Keys → View API key**, then:

```bash
printf "client_id: "; read -r BW_ID
printf "client_secret: "; read -rs BW_SECRET; echo
printf "Master password: "; read -rs BW_PW; echo
kubectl create secret generic vaultwarden-login -n vault --from-literal=BW_CLIENTID="$BW_ID" \
  --from-literal=BW_CLIENTSECRET="$BW_SECRET" --from-literal=BW_PASSWORD="$BW_PW"
unset BW_ID BW_SECRET BW_PW
```

### 4. Deploy

```bash
kubectl create namespace dns   # for Pi-hole, skip if it exists
kubectl create namespace apps  # for FileBrowser and the other apps, skip if it exists
helm repo add external-secrets https://charts.external-secrets.io
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.15.0 \
  -n external-secrets --create-namespace --wait
helm upgrade --install cluster-secrets ./helm/cluster-secrets -n vault
kubectl get externalsecrets -A
```

Needs [homecloud-operator](../homecloud-operator/README.md#installation). Every row should show `SecretSynced`.

On a brand new cluster, create the secret `tailscale-auth` by hand first, as in the [networking README](../networking/README.md), because the names this chart uses come from there.

## Changing a Secret

Edit the item in Vaultwarden, not the Kubernetes secret. **The sync overwrites changes made with `kubectl`.** The new value arrives within about 20 minutes, or sooner with:

```bash
kubectl annotate externalsecret <name> -n <namespace> force-sync=$(date +%s) --overwrite
```

Whatever uses it is then restarted for you, as listed under `credential` in [`values.yaml`](./values.yaml). To see when:

```bash
kubectl get expiringcredentials -A
```

`dockerhub-login`, `aws-vaultwarden-backup` and `tailscale-auth-key` need no restart. The next job uses the first two, and the last is only used to join the first time. `aws-machines-backup` reaches the machines the next time you run [their playbooks](../../../backups/README.md#setting-it-up).

## Adding a Secret

1. Add a Login item to the shared collection. Give it a name that no other item's name contains
2. Add an entry under `secrets` in [`values.yaml`](./values.yaml)
3. Run `helm upgrade cluster-secrets ./helm/cluster-secrets -n vault`

Under `credential`, list what to restart when it changes. If it stops working on a date, add `vaultItem` and `lifetime` there to get an alert 30 days ahead. A password that is only old needs no reminder. For an item that Kubernetes does not need, such as the VM's key, use `credentials` instead. The dates of chores, such as the [restore drill](../../../backups/restore-drill.md), are there too. See [ExpiringCredential](../homecloud-operator/README.md#expiringcredential).

**Changing only the item is not enough for the VM.** The reminder goes away, but the VM uses the old key until you [replace it there](../gluetun/vpn-keys.md#vm) too.

## Secrets Kept Elsewhere

| Secret | Where it is |
|---|---|
| `vaultwarden-login` | Created by hand, since it opens the vault |
| Private key of the Vaultwarden backups | Only [on your Mac](../vaultwarden/README.md#backups), and not in the cluster |
| `garage-creds`, `garage-rpc` | Generated by the [Garage chart](../garage/README.md) |
| `uptime-kuma-admin` | Generated by the [Uptime Kuma chart](../uptime-kuma/README.md#logging-in). Save a copy in Vaultwarden |
| `ntfy-login` | Generated by the [ntfy chart](../ntfy/README.md#installation). Save the phone's password in Vaultwarden |
| `handrail-internal` | Generated by the [Handrail chart](../handrail/README.md) |
| `handrail-ssh` | Generated by `deploy_handrail.yaml`. The key for the buttons, which works for a list of commands only |
| `loki-push` | Generated by the [Loki chart](../loki/README.md). Lets the PostgreSQL Pi send logs |
| `homecloud-ca`, `homecloud-tls` | Created and renewed by cert-manager, see the [networking chart](../networking/README.md#certificates) |
| Scraper database password and OpenWeather key | GitHub Actions secrets, [built into the private image](../../web-scraping/README.md#secrets-management) |
| The other PostgreSQL passwords | `ansible/vars/secrets.yaml`, encrypted with Ansible Vault |

## Troubleshooting

```bash
kubectl describe externalsecret <name> -n <namespace>
kubectl logs -n external-secrets deploy/external-secrets
kubectl logs -n vault deploy/cluster-secrets
```

- **`SecretSyncedError`**: no item has that name, or more than one matches
- **`could not update secret`**: a field is empty. Fill it in, or change the cluster account's collection access from **View items, hidden passwords** to **View items**. The existing Kubernetes secret is left alone
- **CLI pod restarts**: the login in `vaultwarden-login` is wrong
- One failed request to `api.bitwarden.com` at startup is normal. The CLI tries its default server before switching to yours
