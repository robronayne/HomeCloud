# Replacing the AWS Keys of the Backups

For when a key leaked, or a machine that had one is gone. AWS keys never stop working by themselves, so nothing reminds you. Each key can only add backups of its own, not read or delete them, except the first, which can do both.

| Key | Who uses it | Go to |
|---|---|---|
| Photos and documents | Immich and Papra on the VM | [Photos and Documents](#photos-and-documents) |
| Vaultwarden | A job in the cluster, every night | [Vaultwarden](#vaultwarden) |
| The machines | The master, the postgres Pi and the VM, every night | [Machines](#machines) |

Each takes about 10 minutes, and one night of waiting. The old key works until you delete it, so no backup is missed.

**You need** Terraform and your own AWS login on your Mac, and the Terraform state, which is only on the computer that made the buckets. Check that `terraform plan` says **No changes** before you start:

```bash
cd ~/Documents/Git/HomeCloud/vm/photos/terraform
terraform plan
```

**Do not use `terraform apply -replace`.** It deletes the old key before anything has the new one.

## Photos and Documents

1. Create the new key. The second command makes Terraform forget the old one, without deleting it. The third should say `1 to add, 0 to change, 0 to destroy`:

   ```bash
   OLD=$(terraform output -raw aws_access_key_id); echo "$OLD"
   terraform state rm aws_iam_access_key.immich
   terraform apply
   ```

2. Put it in the `.env` of both stacks on the VM, and restart their backups. The key goes through SSH and is not shown:

   ```bash
   for stack in photos papra; do
     printf '%s\n' "$(terraform output -raw aws_access_key_id)" "$(terraform output -raw aws_secret_access_key)" |
       ssh homecloud@vm "cd /opt/homecloud/stacks/$stack && read -r id && read -r secret &&
         sudo sed -i -e \"s|^AWS_ACCESS_KEY_ID=.*|AWS_ACCESS_KEY_ID=\$id|\" \
           -e \"s|^AWS_SECRET_ACCESS_KEY=.*|AWS_SECRET_ACCESS_KEY=\$secret|\" .env"
   done
   ssh homecloud@vm 'cd /opt/homecloud/stacks/photos && docker compose up -d s3-sync
     cd /opt/homecloud/stacks/papra && docker compose up -d backup'
   ```

3. Both back up as soon as they start. After a few minutes, this should show `succeeded` for each region, and no `ERROR`. Papra may say that nothing changed, which proves nothing about the key, so go by Immich, which has the same one:

   ```bash
   ssh homecloud@vm 'docker logs --since 15m immich_s3_sync; docker logs --since 15m papra_backup'
   ```

4. **The next morning**, look at **Backups** in the **VM - Health** dashboard. Every row should say `Worked`. Then delete the old key:

   ```bash
   aws iam list-access-keys --user-name immich-prod-user --query 'AccessKeyMetadata[].[AccessKeyId,CreateDate]' --output text
   aws iam delete-access-key --user-name immich-prod-user --access-key-id <the older one>
   ```

5. If `vm/photos/docker/.env` or `vm/papra/.env` exists on your Mac or the PC, update the key there too. It is only used when the VM is built again

## Vaultwarden

1. Create the new key, as above:

   ```bash
   OLD=$(terraform output -raw vault_backup_access_key_id); echo "$OLD"
   terraform state rm aws_iam_access_key.vault_backup
   terraform apply
   ```

2. In [Vaultwarden](https://vaultwarden.homecloud.internal), replace both the username and the password of `aws-vaultwarden-backup`. This prints the first, and copies the second without showing it:

   ```bash
   terraform output -raw vault_backup_access_key_id; echo
   terraform output -raw vault_backup_secret_access_key | pbcopy
   ```

3. Load it, wait a minute, and back up:

   ```bash
   kubectl annotate externalsecret vaultwarden-backup-aws -n vault force-sync=$(date +%s) --overwrite
   kubectl get secret vaultwarden-backup-aws -n vault -o jsonpath='{.data.accesskey}' | base64 -d; echo   # The new one?
   kubectl create job -n vault --from=cronjob/vaultwarden-backup vaultwarden-backup-newkey
   kubectl logs -n vault -f job/vaultwarden-backup-newkey
   ```

4. If it says `succeeded` three times, delete the old key:

   ```bash
   aws iam delete-access-key --user-name homecloud-prod-vault-backup --access-key-id "$OLD"
   kubectl delete job -n vault vaultwarden-backup-newkey
   ```

## Machines

1. Create the new key, as above:

   ```bash
   OLD=$(terraform output -raw machine_backup_access_key_id); echo "$OLD"
   terraform state rm aws_iam_access_key.machine_backup
   terraform apply
   ```

2. Replace both the username and the password of `aws-machines-backup` in Vaultwarden:

   ```bash
   terraform output -raw machine_backup_access_key_id; echo
   terraform output -raw machine_backup_secret_access_key | pbcopy
   ```

3. Load it, wait a minute, and copy it to the machines:

   ```bash
   kubectl annotate externalsecret machine-backup-aws -n monitoring force-sync=$(date +%s) --overwrite
   cd ../../../cluster/ansible && ansible-playbook playbooks/deploy_backups.yaml
   cd ../../vm/ansible && ansible-playbook playbooks/site.yaml --tags backups
   ```

4. The next morning, if no alert came, delete the old key:

   ```bash
   aws iam delete-access-key --user-name homecloud-prod-vault-machines --access-key-id "$OLD"
   ```

## If It Does Not Work

- **`LimitExceeded`**: a user can have two keys, and an old one was never deleted. Find the one that nothing uses: `aws iam get-access-key-last-used --access-key-id <id>`
- **`InvalidAccessKeyId`** in a log: AWS takes up to a minute to know a new key. After that, the key was not copied completely
- **To go back**: put the old key back in the same place. It works until you delete it
- **A key leaked**: delete it first, and do the rest after. A backup can miss a night
