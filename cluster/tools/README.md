# Tools Image

`robronayne/homecloud-tools`, a small image with `age`, `aws`, `curl`, `jq`, `kubectl`, `sqlite3`, `ssh` and `tar`. The [Vaultwarden backup](../helm/vaultwarden/README.md#backups) and the [monthly patching](../helm/patching/README.md) run in it, and the [VM](../../backups/README.md) uploads its backups with it. The scripts are in the charts, not in the image.

GitHub [builds it](../../.github/workflows/docker-build-tools.yml) when this folder changes on `main`. It has to be **public** on Docker Hub, because the `vault` namespace has no login for private images. There are no secrets in it.

## Changing It

1. Change the [`Dockerfile`](./Dockerfile)
2. Raise the number in [`VERSION`](./VERSION). A version that exists is never replaced
3. Set the same number as the tag in [`vaultwarden/values.yaml`](../helm/vaultwarden/values.yaml), [`patching/values.yaml`](../helm/patching/values.yaml), and the [`backup` role](../../backups/roles/backup/defaults/main.yaml). CI checks that they agree

**Nothing updates it by itself.** Renovate only tells you about a new Alpine. Build a new version every few months, as in the [runbook](../../runbooks/manual-updates.md).

To build it here: `docker build -t robronayne/homecloud-tools:test cluster/tools`
