# The Break-Glass Sheet

For the alert **The yearly check of the break-glass sheet is about to expire**. It takes about 15 minutes.

A backup of the passwords is no use if what opens it is only inside the vault. This sheet is **on paper**, so that you can start again with nothing but the paper and a computer. Keep two: one at home, one somewhere else, both locked away.

**Never photograph it, and keep no file of it.**

## Making the Sheet

On your Mac, from the root of this repository:

```bash
runbooks/break-glass-sheet.sh
open ~/.homecloud/break-glass-sheet.html
```

1. **Print it twice**, straight to the printer and not as a PDF. The backup's key and the Ansible Vault password are filled in. Neither is shown in the terminal
2. **Write the rest by hand**, on both. The script cannot know your master password, and the others are in Vaultwarden
3. **Delete the file**: `rm ~/.homecloud/break-glass-sheet.html`
4. Do step 2 of [the yearly check](#the-yearly-check) once, and lock both sheets away

## What Is on It

| | Without it | Where to find it now |
|---|---|---|
| Master password of your Vaultwarden account | Nothing in the vault opens | Your head |
| Master password of the cluster's account | The cluster gets no secrets | Written down when you made it |
| The backup's private key, the line that starts with `AGE-SECRET-KEY-` | No backup of the vault opens | `~/.homecloud/vaultwarden-backup-key.txt` on your Mac |
| AWS sign-in: email, password, and the setup key of its two-step login | The copies in AWS are out of reach | Vaultwarden. AWS has no recovery codes, so without the setup key a lost phone locks you out |
| Tailscale sign-in, and the recovery codes of the account you use for it | No access from outside, and no new devices | Vaultwarden |
| GitHub sign-in and recovery codes | The repository, and with it how to rebuild | [GitHub's settings](https://github.com/settings/security) |
| Ansible Vault password | The PostgreSQL passwords in `secrets.yaml` do not open | `~/.vault_password_file` on your Mac |
| The names of the buckets: `homecloud-prod-vault-1-700ceef7` and `homecloud-prod-vault-2-700ceef7` | | They are not secret, but save you a search |
| The address of [Getting the Passwords Back](./vaultwarden-restore.md) | | The same |

## The Yearly Check

1. **Read each line against what is true now.** Sign in to AWS, Tailscale and GitHub with what is on the paper, in a private browser window
2. **Type the backup's key from the paper**, not from your Mac, and open the newest backup with it. Paste nothing:

   ```bash
   mkdir -p ~/vault-restore && chmod 700 ~/vault-restore && cd ~/vault-restore
   (umask 077; nano paper-key.txt)
   aws s3 cp --region us-west-1 s3://homecloud-prod-vault-1-700ceef7/vaultwarden/vaultwarden.tar.age .
   age -d -i paper-key.txt vaultwarden.tar.age | tar -t
   cd && rm -r ~/vault-restore
   ```

   A list of files, with `db.sqlite3` in it, means the key on the paper is right. If `age` is missing: `brew install age`
3. **Check what is handwritten on both copies**
4. If anything changed, [make a new sheet](#making-the-sheet) and destroy the old ones
5. Set `expires` of `break-glass-sheet` in the [cluster-secrets values](../cluster/helm/cluster-secrets/values.yaml) to a year from now, and push it to `main`

**Also update it on the day any of these changes**, above all a master password.

## A New Backup Key

If the sheet or your Mac was stolen, or the key is lost:

```bash
mv ~/.homecloud/vaultwarden-backup-key.txt ~/.homecloud/vaultwarden-backup-key-old.txt
(umask 077; age-keygen -pq=false -o ~/.homecloud/vaultwarden-backup-key.txt)
```

1. Put the public key it prints in `backup.publicKey` in the [vaultwarden values](../cluster/helm/vaultwarden/values.yaml), and push it to `main`
2. [Back up now](../cluster/helm/vaultwarden/README.md#backups), and open it with the new key, as in the check above
3. [Make a new sheet](#making-the-sheet), twice. **Keep the old one for 90 days**, or longer if you want the older backups: they only open with the old key

If it was stolen, someone who also gets into AWS can open the old backups. The passwords in them are still locked with your master password, so change that too.
