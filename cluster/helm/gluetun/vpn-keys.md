# Replacing a ProtonVPN Key

For the alert **The ProtonVPN key is about to expire**. It takes about 5 minutes, and you have 30 days.

| Alert | What stops when it expires | Go to |
|---|---|---|
| ProtonVPN key of the cluster | The scrapers, and new website icons in Vaultwarden | [Cluster](#cluster) |
| ProtonVPN key of the VM | Downloads and searches | [VM](#vm) |

The two keys are separate. Replace only the one in the alert.

## Cluster

1. On **https://account.proton.me/u/0/vpn/WireGuard**, create a configuration named `PiCluster` for **GNU/Linux**. Leave the other options as they are, and copy the `PrivateKey`. Proton shows it only once
2. In [Vaultwarden](https://vaultwarden.homecloud.internal), replace the password of `protonvpn-wireguard-cluster` with it
3. Wait. Within about 20 minutes the cluster loads the key, restarts the VPN, and checks that it works. `VERIFIED` should say `Passed`:

   ```bash
   kubectl get expiringcredential -n vpn protonvpn
   ```

   To not wait: `kubectl annotate externalsecret protonvpn -n vpn force-sync=$(date +%s) --overwrite`

4. Delete the old `PiCluster` configuration on the Proton page. The two names are the same, so go by the expiry date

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
- **The alert is still there after 20 minutes**: check that you changed the password of the right item. `kubectl describe expiringcredential -n vpn` shows the date it found
- **It says `Failed`**, and you get an alert: the new key does not connect. Create another one, and save it the same way
- **To go back**: the old key works until you delete it. It is in the password history of the item
