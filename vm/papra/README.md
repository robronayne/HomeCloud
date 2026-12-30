# Papra

[Papra](https://github.com/papra-hq/papra) keeps documents that matter, such as taxes. Runs in the [WSL VM](../README.md).

Open **https://papra.homecloud.internal**, with `https`. The name goes through the cluster, which has the certificate, [as Actual's does](../actual/README.md#why-this-one-uses-https). The login is `papra-login` in Vaultwarden.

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

Every night at 02:30, the documents and their database go to [Glacier Deep Archive in two regions](../photos/README.md), in the same buckets as the photos.

- **Encrypted before it leaves**, with `ENCRYPTION_KEY`. AWS sees one file, `papra/papra.tar.gpg`
- **Only when something changed.** Each upload replaces the last, and AWS keeps the replaced ones for a year
- **You get an alert** when it fails, or has not worked for 36 hours. Its log is in Grafana, under **VM - Health**
- **The latest archive is also on the VM**, in `/srv/homecloud/papra/backup`

To back up now: `docker restart papra_backup`. To replace its AWS key: the [runbook](../../runbooks/aws-keys.md#photos-and-documents)

### Restoring

1. In the S3 console, open `papra/papra.tar.gpg` and choose **Initiate restore**. It takes 12 to 48 hours. For an older one, turn on **Show versions** first
2. Download it, and in the VM, unpack it with the key from Vaultwarden:

   ```bash
   docker stop papra
   gpg --decrypt papra.tar.gpg | sudo tar -x -C /srv/homecloud/papra/data
   sudo chown -R 1000:1000 /srv/homecloud/papra/data
   docker start papra
   ```

On a new VM, `.env` needs the same `ENCRYPTION_KEY`, or the documents do not open.
