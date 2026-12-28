# Syncthing Helm Chart

[Syncthing](https://syncthing.net/) keeps folders the same on several devices. This one is always on, so your other devices can sync at different times. Its web page is **https://syncthing.homecloud.internal**.

```
Mac or phone ──► port 22000 on any Pi ──► Syncthing ──► /mnt/ssd/syncthing
(Tailscale)
```

Devices connect straight to it. Finding devices over the internet, relays, and usage reports are turned off.

## Installation

The `/mnt/ssd/syncthing` folder must exist, from `deploy_s3_storage.yaml`. Run these from `cluster/`, after [cluster-secrets](../cluster-secrets/README.md).

### 1. Set the Login

In Vaultwarden, add a Login item named `syncthing-login` to the shared collection, with the username and password you want. Then:

```bash
kubectl create namespace apps  # skip if it exists
helm upgrade cluster-secrets ./helm/cluster-secrets -n vault
kubectl get externalsecret -n apps syncthing-admin
```

It should show `SecretSynced`, which can take a few minutes. Until then the pod waits.

### 2. Deploy

```bash
helm upgrade --install syncthing ./helm/syncthing -n apps
kubectl rollout status -n apps deploy/syncthing --timeout=15m
```

The login is set again on every start, so change it in Vaultwarden, [sync it](../cluster-secrets/README.md#changing-a-secret), and restart the pod.

## Connecting a Device

1. On the web page, copy the ID from **Actions → Show ID**
2. On your device, choose **Add Remote Device** and paste it. Under **Advanced → Addresses**, replace `dynamic` with `tcp://master.homecloud.internal:22000`
3. On the web page, accept the new device
4. Share a folder from either side. On the server, keep it under `/var/syncthing`, such as `/var/syncthing/Documents`

The address needs [Tailscale](../networking/README.md) on the device.

## Storage

Synced folders and settings are in `/mnt/ssd/syncthing` on the master's SSD, so the pod always runs there. `helm uninstall` keeps the folder, and a reinstall uses it again. This is the only copy. [Back it up](../README.md#backing-up-the-apps).

**Syncing is not a backup.** Deleting a file on one device deletes it everywhere. To keep old copies, turn on **File Versioning** in the folder's settings on the server.
