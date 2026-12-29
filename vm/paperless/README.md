# Paperless-ngx

[Paperless](https://docs.paperless-ngx.com/) reads the text of scanned documents, so you can search and tag them. Runs in the [WSL VM](../README.md).

Open **http://paperless.homecloud.internal**. The login is `paperless-login` in Vaultwarden.

## Adding Documents

- **In the browser**: drop files on the page
- **From Windows**: copy them to `\\wsl.localhost\homecloud-vm\srv\homecloud\paperless\consume`. Paperless **takes the file out of that folder** once it has read it, so copy, do not move
- **On a phone**: use an app such as Paperless Mobile with the address above

It reads English. For another language, set `PAPERLESS_OCR_LANGUAGE` in `docker-compose.yml`.

## Setup

1. Copy `.env.example` to `.env` and fill it in. Git ignores the file
2. Deploy: see [Building the VM](../README.md#building-the-vm). Ansible copies it to the VM the first time

The login in `.env` only creates the first user. To change the password later, use **My Profile** in Paperless, and update Vaultwarden.

## Backups

**Nothing backs up the documents yet.** They are in `/srv/homecloud/paperless`, on the VM's own disk, and not in Gitea, so keep the originals. To save a full copy in `export` there:

```bash
docker exec paperless document_exporter ../export
```
