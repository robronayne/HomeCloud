# Vaultwarden Helm Chart

Self-hosted password manager at **https://vaultwarden.homecloud.internal**, for your own passwords and for the cluster's secrets. It works with the Bitwarden browser, desktop, and command line apps.

The [cluster-secrets](../cluster-secrets/README.md) chart copies selected items into Kubernetes.

## Installation

Install the [networking chart](../networking/README.md) first. It provides the name and the HTTPS certificate. Run these from `cluster/`.

### 1. Deploy

```bash
helm upgrade --install vaultwarden ./helm/vaultwarden -n vault --create-namespace --set config.signupsAllowed=true
kubectl rollout status -n vault deploy/vaultwarden
```

### 2. Create Your Accounts, Then Close Signups

Open https://vaultwarden.homecloud.internal and choose **Create account**. Make one for yourself and one for the cluster, as described in the [cluster-secrets README](../cluster-secrets/README.md#1-create-a-cluster-account).

**A master password cannot be recovered**, so write both down somewhere safe outside the vault. Then close signups:

```bash
helm upgrade vaultwarden ./helm/vaultwarden -n vault --set config.signupsAllowed=false
```

## Storage

The data is in the `vaultwarden` claim, on the microSD card of the node the pod first started on. The pod can only run on that node, and **if that card fails, a backup is the only way to get the passwords back**.

`helm uninstall` keeps the claim, and a reinstall uses it again. Deleting the claim or the `vault` namespace deletes the passwords.

## Backups

Backups run only when you run them; nothing is scheduled. Run one after important changes. It is saved to `~/vaultwarden-backups` on your computer, and is well under 1 MB:

```bash
(umask 077; mkdir -p ~/vaultwarden-backups
kubectl exec -n vault deploy/vaultwarden -- /vaultwarden backup &&
kubectl exec -n vault deploy/vaultwarden -- sh -c 'cd /data; tar cz --exclude="db.sqlite3*" --exclude=tmp --exclude=icon_cache *' \
  > ~/vaultwarden-backups/vaultwarden-$(date +%F-%H%M).tgz &&
kubectl exec -n vault deploy/vaultwarden -- sh -c 'rm /data/db_2*.sqlite3'
ls -lh ~/vaultwarden-backups)
```

Passwords in the backup are encrypted with each account's master password.

To restore, set `BACKUP` to the file to use. **This replaces everything in the vault now:**

```bash
BACKUP=~/vaultwarden-backups/vaultwarden-2026-01-31-0900.tgz
kubectl scale -n vault deploy/vaultwarden --replicas=0
kubectl wait -n vault --for=delete pod -l app.kubernetes.io/name=vaultwarden --timeout=60s
kubectl apply -n vault -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: vaultwarden-restore
spec:
  securityContext: {runAsUser: 1000, runAsGroup: 1000}
  containers:
    - name: restore
      image: vaultwarden/server:1.38.0  # Same as in values.yaml
      command: [sleep, "3600"]
      volumeMounts: [{name: data, mountPath: /data}]
  volumes:
    - name: data
      persistentVolumeClaim: {claimName: vaultwarden}
EOF
kubectl wait -n vault --for=condition=Ready pod/vaultwarden-restore --timeout=120s
kubectl exec -i -n vault vaultwarden-restore -- sh -ec \
  'cd /data; tar xz; rm -f db.sqlite3*; mv db_2*.sqlite3 db.sqlite3; ls -l' < "$BACKUP"
kubectl delete pod -n vault vaultwarden-restore --grace-period=1
kubectl scale -n vault deploy/vaultwarden --replicas=1
```

## Notes

- In the Bitwarden apps, choose **Self-hosted** and enter `https://vaultwarden.homecloud.internal`. The device needs [Tailscale and the certificate](../networking/README.md#other-devices)
- The admin page is off, because no admin token is set
- Keep Vaultwarden on your home network and Tailscale. Do not forward a router port to it
