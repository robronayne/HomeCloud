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

The data is in the `vaultwarden` claim, on the microSD card of the node the pod first started on. The pod can only run on that node, and **if that card fails, a [backup](#backups) is the only way to get the passwords back**.

`helm uninstall` keeps the claim, and a reinstall uses it again. Deleting the claim or the `vault` namespace deletes the passwords.

## Backups

Every night at 1:30, a job copies the vault and checks that the copy opens. If anything changed since the last backup, it encrypts the copy and sends it to three places:

```
Vaultwarden's data ──► copy ──► check ──► encrypt ──┬─► Garage, on the master's SSD
 (a worker's card)                                  └─► Gluetun ──► AWS S3, us-west-1 and us-west-2
```

| Copy | Kept | Survives |
|---|---|---|
| Garage, bucket `vault-backup` | The last 5 | A dead card or worker. Needs no internet to restore |
| AWS, `homecloud-prod-vault-1-700ceef7` and `-2-` | The last 5. AWS removes the oldest by itself, a day or two after a new one arrives | The loss of the cluster, or the house |

- **A night with no changes sends nothing**, and still counts as a success. Any change to an item, a file or an account counts, but signing in does not. The file `last-sent` in Garage says what was sent last, and where
- **If a place fails**, the next night sends only what is missing there
- **To restore**, follow [Getting the Passwords Back](../../../runbooks/vaultwarden-restore.md)
- **You get an alert** when one of the copies fails, or none has worked for 36 hours. The result and the log are in Grafana, under **VM - Health**, with the other backups
- **The cluster cannot open its own backups.** It has only the public key, in `backup.publicKey`. The private key is in `~/.homecloud/vaultwarden-backup-key.txt` on your Mac, and nowhere else unless you copy it. **Without it, the backups are worthless**
- **The AWS key can only add backups.** It can neither read nor delete them

Back up now, before a risky change:

```bash
kubectl create job -n vault --from=cronjob/vaultwarden-backup vaultwarden-backup-now
kubectl logs -n vault -f job/vaultwarden-backup-now
kubectl delete job -n vault vaultwarden-backup-now
```

A job started by hand always sends, even if nothing changed, and that counts as one of the 5. The name has to start with `vaultwarden-backup-`, or the alerts do not see it. If the log cannot be read yet, the pod is still starting.

### Setting Up the Backups

1. **The key pair.** Skip this if `backup.publicKey` in [`values.yaml`](./values.yaml) is yours. Otherwise follow [A New Backup Key](#a-new-backup-key)
2. **AWS.** `terraform apply` in [`vm/photos/terraform`](../../../vm/photos/README.md#step-1-deploy-aws-infrastructure) makes the two buckets and a user. Put the names from `terraform output vault_backup_buckets` in `backup.aws.targets`
3. **The AWS key.** In Vaultwarden, add a Login item named `aws-vaultwarden-backup`, as [the others](../cluster-secrets/README.md#2-add-the-items). The first command prints its username, and the second copies its password:

   ```bash
   cd vm/photos/terraform
   terraform output -raw vault_backup_access_key_id; echo
   terraform output -raw vault_backup_secret_access_key | pbcopy
   ```

   Until it is there, only the copy to Garage is made, and you get an alert
4. **The image** is [built by GitHub](../../tools/README.md), and has to be public on Docker Hub
5. Back up now, as above. It should say `succeeded` three times

### A New Backup Key

If your Mac was stolen, or the key is lost:

```bash
mv ~/.homecloud/vaultwarden-backup-key.txt ~/.homecloud/vaultwarden-backup-key-old.txt
(umask 077; age-keygen -pq=false -o ~/.homecloud/vaultwarden-backup-key.txt)
```

1. Put the public key it prints in `backup.publicKey` in [`values.yaml`](./values.yaml), and push it to `main`
2. [Back up now](#backups), and [open it](../../../runbooks/vaultwarden-restore.md#2-open-and-check-it) with the new key
3. **Keep the old key** until 5 newer backups exist. The older ones only open with the old key

If it was stolen, someone who also gets into AWS can open the old backups. The passwords in them are still locked with your master password, so change that too.

## Notes

- In the Bitwarden apps, choose **Self-hosted** and enter `https://vaultwarden.homecloud.internal`. The device needs [Tailscale and the certificate](../networking/README.md#other-devices)
- The admin page is off, because no admin token is set
- Keep Vaultwarden on your home network and Tailscale. Do not forward a router port to it
