# Tools Image

`robronayne/homecloud-tools`, a small image with `age`, `aws`, `sqlite3` and `tar`. The [Vaultwarden backup](../helm/vaultwarden/README.md#backups) runs in it. The scripts are in the charts, not in the image.

GitHub [builds it](../../.github/workflows/docker-build-tools.yml) when this folder changes on `main`. It has to be **public** on Docker Hub, because the `vault` namespace has no login for private images. There are no secrets in it.

## Changing It

1. Change the [`Dockerfile`](./Dockerfile)
2. Raise the number in [`VERSION`](./VERSION). A version that exists is never replaced
3. Set the same number as the tag in [`vaultwarden/values.yaml`](../helm/vaultwarden/values.yaml)

**Nothing updates it by itself.** Build a new version every few months, as in the [runbook](../../runbooks/manual-updates.md).

To build it here: `docker build -t robronayne/homecloud-tools:test cluster/tools`
