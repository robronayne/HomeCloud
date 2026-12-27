# Cluster Secrets Helm Chart

Copies secrets from [Vaultwarden](../vaultwarden/README.md) into Kubernetes. The YAML in Git lists which secrets exist and where they come from, never their values.

## How It Works

```
Vaultwarden ──► Bitwarden CLI pod ──► External Secrets ──► Kubernetes secrets
 (values)         (unlocks vault)      (reads values.yaml)    (used by pods)
```

- [External Secrets](https://external-secrets.io/) checks every 15 minutes, and the CLI refreshes from the vault every 2 minutes
- If Vaultwarden is down, the Kubernetes secrets stay as they are
- Pods read most secrets only when they start, so restart them after a change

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
| `protonvpn-wireguard` | anything | WireGuard private key |
| `dockerhub-login` | `robronayne` | Docker Hub access token |
| `grafana-login` | `admin` | Grafana admin password |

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
helm repo add external-secrets https://charts.external-secrets.io
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.15.0 \
  -n external-secrets --create-namespace --wait
helm upgrade --install cluster-secrets ./helm/cluster-secrets -n vault
kubectl get externalsecrets -A
```

Every row should show `SecretSynced`.

On a brand new cluster, create the `protonvpn` secret by hand first, as in the [Gluetun README](../gluetun/README.md). The CLI is downloaded through the VPN.

## Adding a Secret

1. Add a Login item to the shared collection. Give it a name that no other item's name contains
2. Add an entry under `secrets` in [`values.yaml`](./values.yaml)
3. Run `helm upgrade cluster-secrets ./helm/cluster-secrets -n vault`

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
