# Papra

[Papra](https://github.com/papra-hq/papra) keeps documents that matter, such as taxes. Runs in the [WSL VM](../README.md).

Open **https://papra.homecloud.internal**, with `https`. The name goes through the cluster, which has the certificate, [as Actual's does](../actual/README.md#why-this-one-uses-https). The login is `paperless-login` in Vaultwarden, from the service this replaced. Papra wants an email address, so add `@homecloud.internal` to the username.

## How the Documents Are Protected

- **On the way**: `https`, and only from your tailnet
- **On the disk**: each file is encrypted with `ENCRYPTION_KEY`. Names, tags and dates are not
- **Accounts**: nobody can sign up, so the only account is the one made at setup
- **Their text is never read.** Papra could make it searchable, but would then store it unencrypted

The key is on the same VM as the files. It protects a copy of the files, but not from someone who has the whole PC.

**Save `ENCRYPTION_KEY` in Vaultwarden. Without it, nobody can open the documents.** To see it:

```bash
sudo grep ENCRYPTION_KEY /opt/homecloud/stacks/papra/.env
```

## Setup

1. Copy `.env.example` to `.env` and fill it in. Git ignores the file
2. Deploy: see [Building the VM](../README.md#building-the-vm). Ansible copies it to the VM the first time
3. Let yourself sign up, in the VM:

   ```bash
   cd /opt/homecloud/stacks/papra
   sudo PAPRA_REGISTRATION=true docker compose up -d
   ```

4. Create your account in the browser. It does not check the email address
5. Close it again: `sudo docker compose up -d`

## Backups

**Nothing backs up the documents yet, so keep the originals.** They are in `/srv/homecloud/papra`, on the VM's own disk, and not in Gitea. A copy needs that whole folder and `ENCRYPTION_KEY`.
