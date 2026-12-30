# Replacing a ProtonVPN Key

For the alert **The ProtonVPN key is about to expire**. It takes about 5 minutes, and you have 30 days.

| Alert | What stops when it expires | Go to |
|---|---|---|
| ProtonVPN key of the cluster | The scrapers and phone alerts | [Cluster](#cluster) |
| ProtonVPN key of the VM | Downloads and searches | [VM](#vm) |

The two keys are separate. Replace only the one in the alert.

## Cluster

1. On **https://account.proton.me/u/0/vpn/WireGuard**, create a configuration named `PiCluster` for **GNU/Linux**. Leave the other options as they are, and copy the `PrivateKey`. Proton shows it only once
2. In [Vaultwarden](https://vaultwarden.homecloud.internal), replace the password of `protonvpn-wireguard-cluster` with it
3. Wait 2 minutes, then load it into the cluster:

   ```bash
   kubectl annotate externalsecret protonvpn -n vpn force-sync=$(date +%s) --overwrite
   kubectl rollout restart -n vpn deploy/gluetun
   kubectl rollout status -n vpn deploy/gluetun
   ```

4. Check that it works. This should print an address that is not your home's:

   ```bash
   kubectl exec -n vpn deploy/gluetun -- sh -c \
     'https_proxy=http://127.0.0.1:8888 wget -qO- https://ipinfo.io/ip'
   ```

5. Delete the old `PiCluster` configuration on the Proton page. The two names are the same, so go by the expiry date

## VM

1. On **https://account.proton.me/u/0/vpn/WireGuard**, create a configuration named `HomeCloud VM` for **GNU/Linux**. Leave the other options as they are, and copy the `PrivateKey`. Proton shows it only once
2. In [Vaultwarden](https://vaultwarden.homecloud.internal), replace the password of `protonvpn-wireguard-vm` with it. This only resets the reminder
3. Put it on the VM too, in the line `WIREGUARD_PRIVATE_KEY=`:

   ```bash
   ssh homecloud@vm
   cd /opt/homecloud/stacks/movies
   sudo nano .env
   docker compose up -d
   ```

4. Check that it works. This should print an address that is not your home's:

   ```bash
   docker exec qbittorrent curl -s https://ipinfo.io/ip
   ```

5. Delete the old `HomeCloud VM` configuration on the Proton page. The two names are the same, so go by the expiry date

## If It Does Not Work

- **The pod or container never becomes healthy**: the key was not copied completely. Copy it again, or create another one
- **The alert is still there after 10 minutes**: check that you changed the password of the right item. See [Key Ages](../cluster/helm/cluster-secrets/README.md#key-ages)
- **To go back**: the old key works until you delete it. It is in the password history of the item
