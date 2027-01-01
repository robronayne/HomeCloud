# A Disk That Fails

For any alert about a microSD card, the SSD, or damaged files. Each Pi checks its own disks:

| Check | When | How |
|---|---|---|
| `write` | Every 15 minutes | Writes a small file, reads it back from the disk, and compares |
| `files` | Every week | Looks for damaged files: the system, container images, databases, and the files on the SSD |
| `read` | Every month | Reads each disk from start to end, and asks the SSD how healthy it is |

Linux's own messages about disks also go to Loki, and send an alert within minutes.

## What To Do First

**Do not restart a Pi whose disk has just failed.** While it runs, you can still copy things from it. It may not start again.

| Alert | What it means | Do this |
|---|---|---|
| **can no longer write to** | The disk had an error, and Linux stopped writing to protect it | [Save what you can](#save-what-you-can), then [replace it](../../../boot/replace-card.md) today |
| **is missing** | The drive is not there. Mostly a loose cable | [The SSD Is Missing](#the-ssd-is-missing) |
| **is failing** | What was written did not come back the same | [Save what you can](#save-what-you-can), then [replace it](../../../boot/replace-card.md) within days |
| **says that it will fail** | The SSD's own opinion. It is usually right | The same |
| **has errors in the file system**, **bad sectors**, or **spots that cannot be read** | Something went wrong before. A cable, weak power, or a worn disk | [Look closer](#look-closer), and order a new one if it is the disk |
| **Disk errors**, from the logs | Linux had to try something again | [Look closer](#look-closer) |
| **Damaged files** | The disk works, but some files have changed by themselves | [Damaged Files](#damaged-files) |
| **are not being checked** | A check stopped, or takes too long | On that Pi: `journalctl -u 'homecloud-disk-check@*' -n 50` |

## Look Closer

On the Pi:

```bash
sudo journalctl -u 'homecloud-disk-check@*' -p info --since -40d | grep -E 'ERROR|WARN'
sudo journalctl -k --since -7d | grep -iE 'mmc|sd[a-z]|ext4|I/O error|usb.*disconnect'
vcgencmd get_throttled      # Anything but 0x0: the power supply is too weak, which also causes disk errors
sudo smartctl -a /dev/sda   # The SSD, on the master
```

- **Once, with a weak power supply or after a power cut**: fix that first. Then run the check again: `sudo systemctl start homecloud-disk-check@read`. A 32 GB card takes about half an hour, and a 256 GB one about 4 hours
- **`usb ... disconnect`** on the master is the cable, the port or the power of the SSD, not the SSD itself
- **The same again after that**: replace it. A card that has started to fail does not recover

After you have looked at errors in the file system, a restart repairs what it can and sets the count back to 0.

## Save What You Can

From your Mac, while the Pi still runs. **The copy holds secrets**, so delete it when you are done.

```bash
mkdir -p ~/rescue && chmod 700 ~/rescue
```

- **A worker** has the only copy of the data of some services. To see which: `kubectl get pvc -A -o custom-columns=APP:.metadata.name,PI:.metadata.annotations.volume\\.kubernetes\\.io/selected-node`

  ```bash
  rsync -a --rsync-path="sudo rsync" worker3:/var/lib/rancher/k3s/storage/ ~/rescue/worker3/
  ```

- **The SSD**: `rsync -a --exclude=/k3s/agent --exclude=/garage --rsync-path="sudo rsync" master:/mnt/ssd/ ~/rescue/ssd/`
- **The card of the master** holds nothing that Ansible does not make again. The one of postgres only has the surf data, which may be lost

## The SSD Is Missing

Kubernetes stops when the SSD goes away, because its database is on it. Services on the workers keep running, but nothing can be changed or restarted. `kubectl` does not answer.

1. Push in the USB cable at both ends. Use a **blue USB 3 port**, and a short cable. If you have a powered USB hub, use it
2. Restart the master: `ssh pi@master.local sudo reboot`. After a disconnect the drive often returns under another name, and only a restart mounts it again
3. Check that both are there. The second should show `/mnt/ssd/k3s`, or the drive with `[/k3s]`:

   ```bash
   ssh pi@master.local 'findmnt /mnt/ssd; findmnt /var/lib/rancher/k3s; systemctl is-active k3s'
   kubectl get nodes
   ```

**k3s never starts without the SSD.** It would create a new and empty cluster on the card. If `journalctl -u k3s` mentions `.homecloud-ssd`, the drive is what is missing.

If `sudo dmesg | grep uas_eh` shows lines, the USB adapter of the drive hangs in its faster mode, UAS. Look up its ID with `lsusb`, and set it in `extra_boot_settings` in [host_vars/master.yaml](../../host_vars/master.yaml). Then run `deploy_cluster.yaml` with `--limit master`, which also restarts the master.

If the drive does not appear in `lsblk` with another cable and port either, it is dead: [The SSD Is Dead](../../../boot/replace-card.md#the-ssd-is-dead).

## Damaged Files

A file changed although nobody wrote to it. On the Pi, this lists them:

```bash
sudo journalctl -u homecloud-disk-check@files --since -8d | grep Damaged
```

| Kind | How to repair it |
|---|---|
| `system` | Install its package again: `dpkg -S <file>` says which, then `sudo apt install --reinstall <package>` |
| `images` | `sudo k3s crictl images --no-trunc` lists the images. Remove the one with that checksum with `sudo k3s crictl rmi <image>`, and restart the service, which downloads it again. If none has it, it is a part of one: `sudo k3s crictl rmi --prune` |
| `databases` | **Stop the service first**, so that a damaged database does not replace the good backups. Then restore it: [Vaultwarden](../../../helm/vaultwarden/restore.md), [FileBrowser and Syncthing](../../../../backups/README.md#filebrowser-and-syncthing). Pi-hole, Uptime Kuma, Grafana and Portainer have no backup, but their settings come from the charts: delete the claim, and Flux creates an empty one |
| `files` | Under `/usr/local` or `/boot/firmware`: delete the file and run `ansible-playbook playbooks/site.yaml`. On the SSD: restore that file from [the backup](../../../../backups/README.md#filebrowser-and-syncthing) |

Then check again, and the alert goes away: `sudo systemctl start homecloud-disk-check@files`

**One damaged file can be bad luck. Two in different places, or another one a week later, is the disk.** [Replace it](../../../boot/replace-card.md).
