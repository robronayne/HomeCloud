# Tailscale Sign-Ins and Keys

For the alert **The Tailscale sign-in of the Windows device is about to expire**, or when a device loses every service at once.

| What you need | Go to |
|---|---|
| A phone or computer has to sign in again | [Sign In Again](#sign-in-again) |
| A device you trust should stay signed in | [Turn Expiry Off](#turn-expiry-off) |
| The cluster or the VM joins from scratch | [A New Auth Key](#a-new-auth-key) |

A device stays signed in for 180 days. The cluster and the VM have the tag `tag:homecloud`, so theirs never expires. The 180 days are set in [`tailscale/`](../tailscale/README.md). Expiry can be off for others too. For the dates, open [Machines](https://login.tailscale.com/admin/machines).

## Sign In Again

1. On the device, open Tailscale and sign in, with the same account as before. If it looks connected, sign out first
2. Check it: open https://glance.homecloud.internal
3. Set `expires` of `tailscale-sign-in` in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml) to the new date on the Machines page, and push it to `main`

It keeps its address and name. A device that was removed gets a new address.

## Turn Expiry Off

Only for a device with a screen lock and an encrypted disk that never leaves your hands. If it is lost, it stays on your network until you [remove it](./failed-logins.md#remove-the-device).

1. On [Machines](https://login.tailscale.com/admin/machines), choose **⋯ → Disable key expiry** next to the device
2. If no other device expires, remove the `tailscale-sign-in` entry from the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml), and push it to `main`

Do not do this for a device of someone you share access with.

## A New Auth Key

An auth key is used once, to join. You need one after the cluster was rebuilt, or when the `networking-tailscale` pod never becomes ready because its login is gone. An expired auth key is no problem for a pod that has joined.

1. In [Settings → Keys](https://login.tailscale.com/admin/settings/keys), choose **Generate auth key**. Turn on **Tags** and choose `tag:homecloud`. Leave **Reusable** off
2. **For the cluster**, replace the password of `tailscale-auth-key` in [Vaultwarden](https://vaultwarden.homecloud.internal), and then:

   ```bash
   kubectl annotate externalsecret tailscale-auth -n networking force-sync=$(date +%s) --overwrite
   kubectl rollout restart -n networking deploy/networking-tailscale
   kubectl rollout status -n networking deploy/networking-tailscale
   ```

   Vaultwarden's name goes through Tailscale. With the cluster off the tailnet, run `kubectl port-forward -n vault svc/vaultwarden 8080:80` at home and open http://localhost:8080. On a brand new cluster there is no Vaultwarden yet, so [create the secret by hand](../cluster/helm/networking/README.md#2-deploy)
3. **For the VM**, `bootstrap.ps1` prints a login link, so it needs no key. See [its README](../vm/README.md#names-and-remote-access)
4. If it joined as a new machine, remove the old one on the Machines page. Then check that the new one's routes are approved. If you set `tailscale.address`, [change it](../cluster/helm/networking/README.md#seeing-which-device-it-is), and for the VM `vm.address`

## If It Does Not Work

- **At home without Tailscale**, SSH still works: `ssh -i ~/.ssh/cluster_key pi@master.local`. So does `kubectl --server https://master.local:6443 get nodes`
- **Signed in, but no names**: see [Troubleshooting](../cluster/helm/networking/README.md#troubleshooting) of the networking chart. Another VPN on the device is a common cause
