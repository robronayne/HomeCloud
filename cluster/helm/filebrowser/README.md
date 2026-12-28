# FileBrowser Helm Chart

[FileBrowser Quantum](https://github.com/gtsteffaniak/filebrowser) is a small private cloud. Upload, download, and organize files from any browser or phone, at **https://filebrowser.homecloud.internal**.

It is the maintained fork of File Browser, which was archived in 2026 and no longer gets security fixes.

## Installation

The `/mnt/ssd/filebrowser` folder must exist, from `deploy_s3_storage.yaml`. Run these from `cluster/`, after [cluster-secrets](../cluster-secrets/README.md).

### 1. Set the Password

In Vaultwarden, add a Login item named `filebrowser-login` to the shared collection, with the username `admin` and a password of at least 12 characters. Then:

```bash
kubectl create namespace apps  # skip if it exists
helm upgrade cluster-secrets ./helm/cluster-secrets -n vault
kubectl get externalsecret -n apps filebrowser-admin
```

It should show `SecretSynced`, which can take a few minutes. Until then the pod waits.

### 2. Deploy

```bash
helm upgrade --install filebrowser ./helm/filebrowser -n apps
kubectl rollout status -n apps deploy/filebrowser --timeout=15m
```

The password is set again on every start, so change it in Vaultwarden, [sync it](../cluster-secrets/README.md#changing-a-secret), and restart the pod.

## Using It

Sign in as `admin` and drag files onto the page. On a phone, open the same address and use the upload button. The device needs [Tailscale and the certificate](../networking/README.md#other-devices).

## Storage

Uploads are ordinary files in `/mnt/ssd/filebrowser/files` on the master's SSD, so the pod always runs there. Accounts and thumbnails are in `/mnt/ssd/filebrowser/data`. `helm uninstall` keeps the folder, and a reinstall uses it again. This is the only copy. [Back it up](../README.md#backing-up-the-apps).

## FileBrowser or Syncthing?

- **FileBrowser**: put a file on the server now, and get it from any device later
- **[Syncthing](../syncthing/README.md)**: keep a whole folder the same on several devices automatically
