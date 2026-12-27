# Vaultwarden Helm Chart

Self-hosted password manager at **https://master**, for your own passwords and for the cluster's secrets. It works with the Bitwarden browser, desktop, and command line apps.

The [cluster-secrets](../cluster-secrets/README.md) chart copies selected items into Kubernetes.

## Installation

Run these from `cluster/`.

### 1. Create the Data Directory

```bash
cd ansible && ansible-playbook playbooks/deploy_s3_storage.yaml && cd ..
```

### 2. Deploy

```bash
helm upgrade --install vaultwarden ./helm/vaultwarden -n vault --create-namespace --set config.signupsAllowed=true
kubectl rollout status -n vault deploy/vaultwarden
```

### 3. Trust the Certificate

The chart creates its own certificate, so your Mac has to be told to trust it. macOS asks for your password:

```bash
kubectl get secret vaultwarden-tls -n vault -o jsonpath='{.data.ca\.crt}' | base64 -d > /tmp/vaultwarden-ca.crt
security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db /tmp/vaultwarden-ca.crt
```

### 4. Create Your Accounts, Then Close Signups

Open https://master and choose **Create account**. Make one for yourself and one for the cluster, as described in the [cluster-secrets README](../cluster-secrets/README.md#1-create-a-cluster-account).

**A master password cannot be recovered**, so write both down somewhere safe outside the vault. Then close signups:

```bash
helm upgrade vaultwarden ./helm/vaultwarden -n vault --set config.signupsAllowed=false
```

## Backups

Backups run only when you run them; nothing is scheduled. Run one after important changes. It is saved to `/mnt/ssd/vaultwarden-backups` on the master node, and is well under 1 MB:

```bash
kubectl exec -n vault deploy/vaultwarden -- /vaultwarden backup
ssh pi@master 'sudo sh -ec "
  umask 077; mkdir -p /mnt/ssd/vaultwarden-backups; cd /mnt/ssd
  tar czf vaultwarden-backups/vaultwarden-$(date +%F-%H%M).tgz --exclude=db.sqlite3* --exclude=tmp --exclude=icon_cache vaultwarden
  rm vaultwarden/db_2*.sqlite3
  ls -lh vaultwarden-backups"'
```

Passwords in the backup are encrypted with each account's master password.

**These backups are on the same SSD as the live data**, so they help with mistakes and bad upgrades, but not if the SSD fails. To keep a copy on your Mac as well:

```bash
ssh pi@master "sudo tar c -C /mnt/ssd vaultwarden-backups" | tar x -C ~
```

To restore:

1. Stop Vaultwarden: `kubectl scale -n vault deploy/vaultwarden --replicas=0`
2. In `/mnt/ssd/vaultwarden`, delete `db.sqlite3`, `db.sqlite3-wal`, and `db.sqlite3-shm`
3. Unpack the archive from `/mnt/ssd/vaultwarden-backups` in `/mnt/ssd`, and rename `db_*.sqlite3` to `db.sqlite3`. The files must belong to user and group `1000`
4. Start it again with `--replicas=1`

## Renewing the Certificate

The certificate lasts 820 days from install. To replace it, delete the secret, upgrade, and trust the new certificate as in step 3:

```bash
kubectl delete secret vaultwarden-tls -n vault
helm upgrade vaultwarden ./helm/vaultwarden -n vault
kubectl rollout restart -n vault deploy/cluster-secrets
```

## Notes

- Other devices need `master` to resolve to the master node, and must trust the same certificate
- The admin page is off, because no admin token is set
- Keep Vaultwarden on your home network. Do not forward a router port to it
