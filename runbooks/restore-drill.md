# Restore Drill

For the alert **The half-year proof that the backups can be restored is about to expire**. A backup that nobody has restored is a guess.

Each part goes to a copy. **Nothing here changes a running service.** All of it takes about 45 minutes, plus up to two days of waiting for the photo, so start with [that one](#4-a-photo-from-glacier).

Write the times in the [table](#how-long-it-took) at the end.

## 1. The Passwords

From AWS, with the key [on paper](./break-glass.md), and without the cluster:

1. Do steps [1, from AWS](./vaultwarden-restore.md#1-fetch-the-backup), and [2](./vaultwarden-restore.md#2-open-and-check-it) of Getting the Passwords Back, with the key typed from the sheet
2. Start it [on your Mac](./vaultwarden-restore.md#with-no-cluster), sign in at http://localhost:8080, and look for the newest item you remember saving
3. Stop it with `Ctrl+C`, and run `rm -r ~/vault-restore`

## 2. A Database From Gitea

Sonarr's, on the VM, into a temporary file:

```bash
ssh homecloud@vm
cd "$(mktemp -d)"
sudo git -C /var/lib/homecloud/config-history log -3 --format='%h %ad %s' -- databases/movies/sonarr
sudo git -C /var/lib/homecloud/config-history show HEAD:databases/movies/sonarr/sonarr.db.sql > sonarr.sql
sqlite3 sonarr.db < sonarr.sql
sqlite3 sonarr.db "pragma integrity_check; select count(*) from Series"
rm sonarr.sql sonarr.db; exit
```

It should print `ok`, and about as many series as Sonarr shows. For a real restore, see [Backups](../vm/README.md#backups).

## 3. The Cluster Itself

k3s saves its database twice a day, but only on the master's own card. This starts the newest copy inside Docker on your Mac, with no network, so that it cannot reach the real cluster. **The copy holds every secret in the clear**, so delete it at the end.

```bash
mkdir -p ~/k3s-drill && chmod 700 ~/k3s-drill && cd ~/k3s-drill
S=/var/lib/rancher/k3s/server
ssh master "sudo sh -c 'cat \$(ls -t $S/db/snapshots/* | head -1)'" > snapshot
ssh master "sudo cat $S/token" > token
IMAGE=rancher/k3s:$(kubectl get node master -o jsonpath='{.status.nodeInfo.kubeletVersion}' | tr + -)
docker run -d --name k3s-drill --privileged --network none -v "$PWD:/in:ro" --entrypoint sh "$IMAGE" -c '
  ip addr add 10.9.9.9/32 dev lo; ip route add default dev lo
  k3s server --cluster-reset --cluster-reset-restore-path=/in/snapshot --token "$(cat /in/token)"
  exec k3s server --disable-agent --node-ip 10.9.9.9 --token "$(cat /in/token)"'
```

After about a minute, this should list the same deployments as the real cluster:

```bash
docker exec k3s-drill kubectl get deployments -A
```

If it does not, `docker logs k3s-drill` says why. Then clean up:

```bash
docker rm -fv k3s-drill; cd && rm -r ~/k3s-drill
```

**For real**, on a new master with the same k3s version, a saved snapshot and its token do the same: stop k3s, run `k3s server --cluster-reset --cluster-reset-restore-path=<file> --token <token>`, and start it again. Without a copy that left the master, rebuild with the [Helm README](../cluster/helm/README.md#fresh-install) instead.

## 4. A Photo From Glacier

1. Pick a photo, and ask for it. `Standard` takes about 12 hours and `Bulk` up to 48. For one photo either costs less than a cent:

   ```bash
   B=$(terraform -chdir=$HOME/Documents/Git/HomeCloud/vm/photos/terraform output -raw s3_cold_storage_1)
   aws s3api list-objects-v2 --region us-west-1 --bucket $B --prefix upload/library/ \
     --max-items 20 --query 'Contents[].[Size,Key]' --output text
   PHOTO='<the key of one, with a size of a few MB>'
   aws s3api restore-object --region us-west-1 --bucket $B --key "$PHOTO" \
     --restore-request 'Days=3,GlacierJobParameters={Tier=Standard}'
   ```

2. **The next day**, set `B` and `PHOTO` again. This says `ongoing-request="false"` once it is ready:

   ```bash
   aws s3api head-object --region us-west-1 --bucket $B --key "$PHOTO" --query Restore
   aws s3 cp --region us-west-1 "s3://$B/$PHOTO" ~/Downloads/
   ```

3. Open it. For everything at once, see [Disaster Recovery](../vm/photos/README.md#disaster-recovery)

## How Long It Took

| Date | Passwords | Sonarr | Cluster | Photo | Notes |
|---|---|---|---|---|---|
| | | | | | |

Commit the new row. Then set `expires` of `restore-drill` in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml) to 6 months from now, and push it to `main`.

**If something did not work, that is what the drill is for.** Fix the runbook in the same commit.
