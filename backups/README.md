# Backups of the Machines

Every night, the Pis and the VM each copy what cannot be replaced, check the copy, encrypt it, and send it to AWS in two regions. Once a month they put the databases back into an empty one, to prove that it works.

| Backup | From | What is in it | When |
|---|---|---|---|
| `kubernetes` | master | The newest copy that k3s made of its database, and the token that opens it | 4:40 |
| `ssd` | master | The files of FileBrowser and Syncthing | 4:40 |
| `surf_analytics` | postgres | The database, and its users. The last 5 also stay on the Pi | 4:40 |
| `actual` | VM | Budgets | 1:10 |
| `settings` | VM | Gitea's history of every setting, and the generated passwords | 1:10 |

These have their own: [Vaultwarden](../cluster/helm/vaultwarden/README.md#backups), [photos](../vm/photos/README.md), and [Papra](../vm/papra/README.md#backups). Garage has none, because it holds only logs and a second copy of the Vaultwarden backups.

- **Where**: the same two buckets as Vaultwarden, as `machines/<machine>/<backup>.tar.age`. AWS keeps the newest 5
- **A night with no changes sends nothing.** `kubernetes` and `surf_analytics` change all the time, so they are sent every night
- **The machines cannot open or delete them.** They only have the public key, and an AWS key that can only add. The private key is `~/.homecloud/vaultwarden-backup-key.txt` on your Mac. **Without it, the backups are worthless**
- **You get an alert** when a backup fails, or has not worked for 36 hours

## Setting It Up

1. **AWS.** `terraform apply` in [`vm/photos/terraform`](../vm/photos/README.md#step-1-deploy-aws-infrastructure) makes a user that can only add files under `machines/`
2. **The AWS key.** In Vaultwarden, add a Login item named `aws-machines-backup`, as [the others](../cluster/helm/cluster-secrets/README.md#2-add-the-items). The first command prints its username, and the second copies its password:

   ```bash
   cd vm/photos/terraform
   terraform output -raw machine_backup_access_key_id; echo
   terraform output -raw machine_backup_secret_access_key | pbcopy
   ```

3. **Wait** until this says `SecretSynced`: `kubectl get externalsecret machine-backup-aws -n monitoring`
4. **Install it**, from your Mac. Both read the key from the cluster:

   ```bash
   cd cluster/ansible && ansible-playbook playbooks/deploy_backups.yaml
   cd ../../vm/ansible && ansible-playbook playbooks/site.yaml --tags backups
   ```

5. Back up now, as below

## Back Up Now

On the machine:

```bash
sudo systemctl start homecloud-backup@kubernetes          # or another name from the table
journalctl -u homecloud-backup@kubernetes -n 20           # should say "succeeded" twice
systemctl list-timers 'homecloud-*'                       # when the next ones run
```

If it fails, the log says why. The most common:

| It says | Do this |
|---|---|
| `There is no AWS key` | Step 2 to 4 above |
| `is damaged` | The original is damaged, not only the copy. **Keep the backups you have**, and look at the [disk](../runbooks/disk-health.md#damaged-files) |
| `the limit is 5120 MB` | FileBrowser or Syncthing has grown. Raise `backup_max_mb` in the [role's settings](./roles/backup/defaults/main.yaml), or keep the large files somewhere else |

## Restoring

On your Mac, with your own AWS sign-in and `brew install age awscli`. This fetches one and opens it:

```bash
mkdir -p ~/restore && chmod 700 ~/restore && cd ~/restore
MACHINE=vm; NAME=actual          # From the table above. The machine is master, postgres or vm
aws s3 cp --region us-west-1 "s3://homecloud-prod-vault-1-700ceef7/machines/$MACHINE/$NAME.tar.age" .
mkdir "$NAME" && age -d -i ~/.homecloud/vaultwarden-backup-key.txt "$NAME.tar.age" | tar -x -C "$NAME"
ls -l "$NAME"
```

**For an older one**, list the versions, and fetch the one you want:

```bash
aws s3api list-object-versions --region us-west-1 --bucket homecloud-prod-vault-1-700ceef7 \
  --prefix "machines/$MACHINE/$NAME" --query 'Versions[].[LastModified,Size,VersionId]' --output text
aws s3api get-object --region us-west-1 --bucket homecloud-prod-vault-1-700ceef7 \
  --key "machines/$MACHINE/$NAME.tar.age" --version-id <id> "$NAME.tar.age"
```

Then put it back. Afterwards, delete the copy: `rm -r ~/restore`.

### Kubernetes

See [The SSD Is Dead](../runbooks/replace-card.md#the-ssd-is-dead).

### FileBrowser and Syncthing

```bash
kubectl scale -n apps deploy --all --replicas=0
kubectl wait -n apps --for=delete pod --all --timeout=2m
rsync -a --rsync-path="sudo rsync" ~/restore/ssd/ master:/mnt/ssd/
ssh master 'sudo chown -R 1000:1000 /mnt/ssd/filebrowser /mnt/ssd/syncthing'
kubectl scale -n apps deploy --all --replicas=1
```

This keeps files that are newer than the backup and have another name. For one file, copy only that one.

### PostgreSQL

Into a database with another name first, so that nothing is lost if it goes wrong:

```bash
scp ~/restore/surf_analytics/surf_analytics.dump postgres:/tmp/
ssh postgres
sudo install -o postgres -m 600 /tmp/surf_analytics.dump /var/lib/surf.dump && sudo rm /tmp/surf_analytics.dump
cd /; sudo -u postgres createdb surf_restored
sudo -u postgres pg_restore --exit-on-error -d surf_restored /var/lib/surf.dump
sudo -u postgres psql -d surf_restored -c 'SELECT max(timestamp) FROM ingested.swell_data' -c 'SELECT count(*) FROM ingested.swell_data'
```

If it looks right, let it take the place of the other one. The scrapers run every hour, so anything they add in between stays in the old one:

```bash
sudo -u postgres psql -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = 'surf_analytics'" \
  -c 'ALTER DATABASE surf_analytics RENAME TO surf_before' -c 'ALTER DATABASE surf_restored RENAME TO surf_analytics'
sudo rm /var/lib/surf.dump
```

Once you are sure, `sudo -u postgres dropdb surf_before`.

### Actual

```bash
rsync -a --rsync-path="sudo rsync" ~/restore/actual/data/ homecloud@vm:/tmp/actual-restore/
ssh homecloud@vm
cd /opt/homecloud/stacks/actual && docker compose stop
sudo mv /srv/homecloud/actual/data /srv/homecloud/actual/data-before
sudo cp -a /tmp/actual-restore /srv/homecloud/actual/data
sudo chown -R --reference=/srv/homecloud/actual/data-before /srv/homecloud/actual/data
docker compose start; sudo rm -r /tmp/actual-restore
```

### Settings of the VM

`vm-config.bundle` is a whole Git repository. `git clone vm-config.bundle` opens it, and then it is the same as [Gitea's](../vm/README.md#backups). `etc-homecloud` holds the generated passwords.

## Restore Tests

On the 15th of each month, a machine puts its newest dump into an empty database, counts the rows, and deletes it again. It never touches the real one, and nothing can reach it over the network.

| Test | On | From |
|---|---|---|
| `surf_analytics` | postgres | The last dump on the Pi |
| `immich` | VM | The dump that Immich's `db-backup` makes every night |

**For the alert that one failed or is late**, run it again and read why:

```bash
sudo systemctl start homecloud-restore-test@immich
journalctl -u homecloud-restore-test@immich -n 30
```

- **`The newest dump is ... hours old`**: the backup that makes it stopped. For Immich, `docker logs immich_db_backup`. For the other, [back up now](#back-up-now)
- **`could not be restored`**: the lines above it say which part of the dump. Make a new dump first, and test again. If that fails too, keep the older ones, and do not upgrade the database until it works
- **`is empty`**: look at the real database before anything else. It may be empty as well

These show that a dump works. That you can get it back **from AWS**, with your key, is what the [restore drill](../runbooks/restore-drill.md) is for.

## Adding a Backup

Add it to `backup_jobs`, for [the master](../cluster/ansible/host_vars/master.yaml), [postgres](../cluster/ansible/host_vars/postgres.yaml) or [the VM](../vm/ansible/group_vars/all.yaml), and install it as in step 4. It is a few lines of shell:

```yaml
- name: example                     # Also its name in AWS
  script: |
    TITLE="Example backup"          # Its name in alerts. The first word has to be different from the others
    collect() { copy_folder /srv/example data --exclude=cache; }
```

`copy_folder` copies databases the right way, even while they are in use, and checks them. Anything else goes in the folder `$data`.
