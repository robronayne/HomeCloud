# Getting the Passwords Back

For when Vaultwarden is gone or damaged: Uptime Kuma says it is down, **Secrets Not Synced** in Grafana fills up, or the Bitwarden app cannot sync.

**Do not sign out of any Bitwarden app.** One that is still signed in has a copy of every password on the device, and usually shows it without the server.

## What Happened?

Most cases need no restore.

| What happened | Do this | Time |
|---|---|---|
| You deleted or changed an item by mistake | Nothing to restore. Deleted items are in the **Trash** for 30 days, and each item has a password history | 1 minute |
| You need one password right now | Open an app that is still signed in | 1 minute |
| Vaultwarden is down, but its Pi is fine | Look first: `kubectl get pods -n vault` and `kubectl logs -n vault deploy/vaultwarden` | |
| Its data is damaged | Steps [1](#1-fetch-the-backup), [2](#2-open-and-check-it), [4](#4-put-it-back), [5](#5-check-the-cluster) | 5 minutes |
| Its Pi or card died | The same, and [3](#3-if-its-pi-is-dead) before 4 | 5 minutes |
| The master or its SSD died too | Get the passwords [on your Mac](#with-no-cluster), rebuild the cluster, then the steps above, from AWS | 10 minutes, and the rebuild |
| The newest backup is bad | [An older one](#an-older-backup) | 15 minutes |

At most a day of changes is lost: the backup runs at 1:30 every night.

## Before You Start

- **The key that opens the backups** is in `~/.homecloud/vaultwarden-backup-key.txt` on your Mac, and on the [break-glass sheet](./break-glass.md). On another computer, type the line that starts with `AGE-SECRET-KEY-` into a file, and use its path as `KEY` below
- **The tools**: `brew install age awscli`

Run everything in one terminal, in an empty folder, from the start:

```bash
mkdir -p ~/vault-restore && chmod 700 ~/vault-restore && cd ~/vault-restore
KEY=~/.homecloud/vaultwarden-backup-key.txt
REPO=~/Documents/Git/HomeCloud
```

## 1. Fetch the Backup

**From Garage**, if the master and its SSD work. This needs no internet. It lists the backups and fetches the newest:

```bash
kubectl port-forward -n storage svc/garage 3900:3900 > /dev/null &
sleep 2
(
  export AWS_ACCESS_KEY_ID=$(kubectl get secret -n storage garage-creds -o jsonpath='{.data.accesskey}' | base64 -d)
  export AWS_SECRET_ACCESS_KEY=$(kubectl get secret -n storage garage-creds -o jsonpath='{.data.secretkey}' | base64 -d)
  garage() { aws --endpoint-url http://127.0.0.1:3900 --region us-east-1 s3 "$@"; }
  garage ls s3://vault-backup/
  newest=$(garage ls s3://vault-backup/ | awk '{print $4}' | sort | tail -1)
  garage cp "s3://vault-backup/$newest" vaultwarden.tar.age
)
kill %1
```

**From AWS**, with your own sign-in. The key in the cluster cannot read backups:

```bash
aws s3 cp --region us-west-1 s3://homecloud-prod-vault-1-700ceef7/vaultwarden/vaultwarden.tar.age .
```

If that region is down, use `us-west-2` and `homecloud-prod-vault-2-700ceef7`. On a computer without the `aws` command set up, sign in at https://console.aws.amazon.com/s3, open the bucket, and download the file.

## 2. Open and Check It

```bash
mkdir data && age -d -i "$KEY" vaultwarden.tar.age | tar -x -C data
sqlite3 data/db.sqlite3 "pragma integrity_check; select email from users"
```

It should print `ok` and the address of both accounts, yours and the cluster's. If not, take [an older one](#an-older-backup). Nothing in the cluster has changed so far.

## 3. If Its Pi Is Dead

Skip this if the Pi works. The data was on that one card, and the claim still points at it.

**This gives up on what is on the card.** If the Pi only fails to start, the card may still be readable in another computer, in `/var/lib/rancher/k3s/storage`.

```bash
kubectl scale -n vault deploy/vaultwarden --replicas=0
kubectl delete pod -n vault -l app.kubernetes.io/name=vaultwarden --force --grace-period=0
kubectl delete jobs -n vault --all
kubectl delete pod -n vault -l app.kubernetes.io/name=vaultwarden-backup --force --grace-period=0
kubectl delete pvc -n vault vaultwarden
helm template vaultwarden "$REPO/cluster/helm/vaultwarden" -n vault -s templates/pvc.yaml | kubectl apply -f -
```

The finished backup jobs have to go too, or the claim is never deleted. If deleting the claim still waits, look for another pod that uses it: `kubectl get pods -n vault`.

The new claim says `Pending` until step 4, which puts it on a Pi that works.

## 4. Put It Back

**This replaces everything in the vault now.** The first command stops Vaultwarden, and the last starts it again:

```bash
kubectl scale -n vault deploy/vaultwarden --replicas=0
kubectl wait -n vault --for=delete pod -l app.kubernetes.io/name=vaultwarden --timeout=60s
IMAGE=$(kubectl get deploy -n vault vaultwarden -o jsonpath='{.spec.template.spec.containers[0].image}')
kubectl apply -n vault -f - <<END
apiVersion: v1
kind: Pod
metadata: {name: vaultwarden-restore}
spec:
  automountServiceAccountToken: false
  securityContext: {runAsNonRoot: true, runAsUser: 1000, runAsGroup: 1000}
  containers:
    - name: restore
      image: $IMAGE
      command: [sleep, "3600"]
      resources: {limits: {memory: 128Mi}}
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      volumeMounts: [{name: data, mountPath: /data}]
  volumes:
    - name: data
      persistentVolumeClaim: {claimName: vaultwarden}
END
kubectl wait -n vault --for=condition=Ready pod/vaultwarden-restore --timeout=180s
```

Then copy the backup in. The old files are only removed once the new ones have arrived:

```bash
age -d -i "$KEY" vaultwarden.tar.age | kubectl exec -i -n vault vaultwarden-restore -- sh -ec '
  rm -rf /data/new; mkdir /data/new; tar -x -C /data/new; test -s /data/new/db.sqlite3
  cd /data; rm -rf db.sqlite3* attachments sends rsa_key* config.json; mv new/* .; rm -r new; ls -l'
kubectl delete pod -n vault vaultwarden-restore --grace-period=1
kubectl scale -n vault deploy/vaultwarden --replicas=1
kubectl rollout status -n vault deploy/vaultwarden
```

Open https://vaultwarden.homecloud.internal and sign in.

## 5. Check the Cluster

```bash
kubectl rollout restart -n vault deploy/cluster-secrets
kubectl get externalsecrets -A        # Every row should say SecretSynced, within about 15 minutes
kubectl get expiringcredentials -A    # Whatever got another secret is restarted, and the VPN key is tested
```

On a rebuilt cluster, first create `vaultwarden-login` again, as in the [cluster-secrets README](../cluster/helm/cluster-secrets/README.md#3-store-the-cluster-accounts-login). It is not in the backup, but the API key is still in the cluster's account.

## With No Cluster

Steps 1, from AWS, and 2. Then, with Docker running:

```bash
docker run --rm -p 127.0.0.1:8080:80 -v "$PWD/data:/data" vaultwarden/server:1.38.0
```

Open http://localhost:8080 and sign in with your master password. Use the version in [`releases.yaml`](../cluster/flux/releases/releases.yaml) or newer. `Ctrl+C` stops it.

Rebuild the cluster, following the [Helm README](../cluster/helm/README.md#fresh-install), and come back to step 4.

## An Older Backup

**In Garage**, the last 90 have a date in their name. In step 1, put the name you want in place of `$newest`.

**In AWS**, each backup is a version of the same file, for at least 90 days:

```bash
aws s3api list-object-versions --region us-west-1 --bucket homecloud-prod-vault-1-700ceef7 \
  --prefix vaultwarden/ --query 'Versions[].[LastModified,Size,VersionId]' --output text
aws s3api get-object --region us-west-1 --bucket homecloud-prod-vault-1-700ceef7 \
  --key vaultwarden/vaultwarden.tar.age --version-id <id> vaultwarden.tar.age
```

## Afterwards

1. **Delete the copy on your Mac**: `rm -r ~/vault-restore`
2. **Look for what the backup missed.** Anything saved since that night is gone. If you replaced a key in that time, the vault has the old one again. Compare the dates in `kubectl get expiringcredentials -A` with what you remember. For the cluster's VPN key you get an alert by itself
3. **Sync each app**, on your phone and computers
4. **Back up again**: `kubectl create job -n vault --from=cronjob/vaultwarden-backup vaultwarden-backup-now`
5. **If something was stolen, not just broken**, replace every secret the cluster could read, starting with the [ProtonVPN](./vpn-keys.md) and [Tailscale](./tailscale.md) keys, then your master passwords
6. **Write down how long it took**, in the table of the [restore drill](./restore-drill.md#how-long-it-took)
