# Replacing a microSD Card or the SSD

For a disk that is dead, or about to be. An alert that brought you here is explained in [A Disk That Fails](../ansible/roles/disk_health/README.md).

| What broke | Go to | Time |
|---|---|---|
| A card that can still be read | [Copy the Card](#copy-the-card). The least work | 1 hour, mostly waiting |
| The card of a worker | [A Worker](#a-worker) | 45 minutes |
| The card of the master | [The Master](#the-master). Kubernetes itself is on the SSD | 45 minutes |
| The card of postgres | [postgres](#postgres) | 45 minutes |
| The SSD | [The SSD Is Dead](#the-ssd-is-dead) | 45 minutes, and a new SSD |

Buy a card made for being written to all the time, such as SanDisk **High Endurance** or **Max Endurance**. 32 GB is enough for all but postgres, which needs 256 GB.

## Copy the Card

The new card needs at least as many bytes as the old one. Two cards of "32 GB" can differ, so a larger one is safer.

1. Shut the Pi down: `ssh worker3 sudo poweroff`. Put its card in your Mac
2. Find its number with `diskutil list external`, here `disk4`. **Check the size twice.** The wrong number in step 4 erases another disk
3. Copy it to a file. This one goes on when a spot cannot be read:

   ```bash
   brew install ddrescue
   diskutil unmountDisk /dev/disk4
   sudo ddrescue -d -r3 /dev/rdisk4 ~/card.img ~/card.map
   ```

4. Put in the new card, run `diskutil list external` again, and write it:

   ```bash
   diskutil unmountDisk /dev/disk4
   sudo dd if="$HOME/card.img" of=/dev/rdisk4 bs=4m status=progress
   ```

5. Put it in the Pi and turn it on. Linux uses the rest of a larger card after `sudo raspi-config nonint do_expand_rootfs` and a restart
6. Look for files that the old card damaged: `sudo systemctl start homecloud-disk-check@files`, and then [here](../ansible/roles/disk_health/README.md#damaged-files)
7. **Delete the copy**, which holds secrets: `sudo rm ~/card.img ~/card.map`

If `ddrescue` could not read more than a few KB, do not trust the copy. Use the steps below instead.

## A New Card for Any Pi

The sections below start with this:

1. Follow steps 1 to 3 of [Boot Configurations](./README.md), with the same name as before
2. The Pi has a new SSH identity, so your Mac must forget the old one first:

   ```bash
   PI=worker3
   for name in $PI $PI.local $PI.homecloud.internal; do ssh-keygen -R $name; done
   ```

## A Worker

Its card had the only copy of the data of the services that ran there. To see which:

```bash
PI=worker3
kubectl get pvc -A -o json | jq -r --arg pi $PI '.items[] | select(.metadata.annotations["volume.kubernetes.io/selected-node"] == $pi) | "\(.metadata.namespace) \(.metadata.name)"'
```

1. [Prepare the new card](#a-new-card-for-any-pi)
2. Make Kubernetes forget the old one. It would refuse a Pi with the same name and another password:

   ```bash
   kubectl delete node $PI
   ```

3. Install everything. The master has to be in the list, because it lets the worker in:

   ```bash
   cd cluster/ansible
   ansible-playbook playbooks/site.yaml --limit master,$PI
   ansible-playbook playbooks/deploy_patch.yaml playbooks/deploy_handrail.yaml   # Without --limit: tells Argo and Handrail about the new SSH identity
   ```

4. The services from the list wait for a folder that is gone. For **Vaultwarden**, follow [Getting the Passwords Back](../helm/vaultwarden/restore.md#3-if-its-pi-is-dead), from step 1. For each of the others, replace the claim with an empty one:

   ```bash
   cd ~/Documents/Git/HomeCloud
   NS=monitoring; NAME=grafana
   kubectl scale -n $NS deploy/$NAME --replicas=0
   kubectl delete pod -n $NS -l app.kubernetes.io/name=$NAME --force --grace-period=0
   kubectl delete pvc -n $NS $NAME
   helm template $NAME cluster/helm/$NAME -n $NS -s templates/pvc.yaml | kubectl apply -f -
   kubectl scale -n $NS deploy/$NAME --replicas=1
   ```

   What you lose: the metrics of the last 15 days, the logs of the last hours, the history of Uptime Kuma, and the statistics of Pi-hole. If you [saved](../ansible/roles/disk_health/README.md#save-what-you-can) the folder, scale the service to 0, copy the files into the new folder, and scale it back to 1

5. Check: `kubectl get nodes`, `kubectl get pods -A | grep -v -e Running -e Completed`, and `kubectl get vpnegress -A`, which should say `Safe`

## The Master

Kubernetes, the apps and Garage are on the SSD, so nothing is lost. **Leave the SSD plugged in.** The playbook recognizes it and does not format it.

1. [Prepare the new card](#a-new-card-for-any-pi), with `PI=master`
2. Install everything:

   ```bash
   cd cluster/ansible
   ansible-playbook playbooks/site.yaml
   ```

3. Kubernetes still remembers the password of the old card. Remove it:

   ```bash
   kubectl delete secret -n kube-system master.node-password.k3s
   ssh master sudo systemctl restart k3s
   ```

4. Check: `kubectl get nodes` lists all four, with their old ages

## postgres

The surf data has no backup and is gone. The scrapers fill the new database every hour. The history of [Handrail](../handrail/README.md) is gone too.

1. [Prepare the new card](#a-new-card-for-any-pi), with `PI=postgres`
2. Install everything. This also creates the users, and an empty database:

   ```bash
   cd cluster/ansible
   ansible-playbook playbooks/site.yaml --limit master,postgres
   ansible-playbook playbooks/deploy_patch.yaml playbooks/deploy_handrail.yaml playbooks/deploy_fluent_bit.yaml
   ```

## The SSD Is Dead

Only if it does not appear with another cable and port, see [The SSD Is Missing](../ansible/roles/disk_health/README.md#the-ssd-is-missing). Meanwhile, services on the workers keep running.

You need a new SSD, and two backups: `kubernetes` and `ssd`. [Fetch both](../../backups/README.md#restoring) from AWS with `MACHINE=master`, first with `NAME=kubernetes` and then with `NAME=ssd`.

**It must be a drive with nothing you need on it.** The playbook takes the largest one on the master, and formats it if it is empty.

1. Make the master forget the old drive, and turn it off. Then change the drive, and turn it on again:

   ```bash
   ssh pi@master.local "sudo sed -i '\|/mnt/ssd|d' /etc/fstab && sudo poweroff"
   ```

2. Set up the new one:

   ```bash
   cd cluster/ansible
   ansible-playbook playbooks/deploy_s3_storage.yaml
   ```

3. Copy the backups over:

   ```bash
   rsync -a --rsync-path="sudo rsync" ~/restore/kubernetes/ pi@master.local:/root/kubernetes/
   rsync -a --rsync-path="sudo rsync" ~/restore/ssd/ pi@master.local:/mnt/ssd/
   ```

4. On the master (`ssh pi@master.local`), prepare the folder and restore the database into it:

   ```bash
   sudo -i
   chown -R 1000:1000 /mnt/ssd/filebrowser /mnt/ssd/syncthing
   systemctl stop k3s
   mkdir -p /mnt/ssd/k3s && touch /mnt/ssd/k3s/.homecloud-ssd
   echo '/mnt/ssd/k3s  /var/lib/rancher/k3s  none  bind,nofail,x-systemd.requires-mounts-for=/mnt/ssd  0 0' >> /etc/fstab
   systemctl daemon-reload && mount /var/lib/rancher/k3s
   k3s --version; cat /root/kubernetes/version      # The first must be the same or newer
   k3s server --cluster-reset --cluster-reset-restore-path=/root/kubernetes/etcd-snapshot --token "$(cat /root/kubernetes/token)"
   systemctl start k3s
   ```

   The long command prints a lot, and ends with `Managed etcd cluster membership has been reset`. That is what you want to see

5. The workers join again by themselves. On your Mac, check it, and let Ansible put the rest in place:

   ```bash
   kubectl get nodes
   ansible-playbook playbooks/site.yaml
   ```

6. **Delete the copies.** They hold every secret of the cluster:

   ```bash
   ssh pi@master.local sudo rm -r /root/kubernetes
   rm -r ~/restore
   ```

The cluster is now as it was at the time of the backup, at most a day and a half ago. Flux deploys what changed on `main` since then. Garage starts empty: the old logs are gone, and Vaultwarden makes a new backup the next night.
