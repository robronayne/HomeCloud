# Actual Budget

[Actual](https://actualbudget.org/) keeps a budget on this server and on each device that opens it. Runs in the [WSL VM](../README.md).

Open **https://actual.homecloud.internal**, with `https`. The password is `actual-login` in Vaultwarden.

## Why This One Uses https

Browsers only run Actual over `https`, or on `localhost`. The VM has no certificate, so this name goes through the cluster, which does:

```
your device ──https──► Traefik on the cluster ──Tailscale──► Caddy on the VM ──► Actual :5006
```

- Your device has to trust the [HomeCloud certificate](../../cluster/helm/networking/README.md#other-devices), as for Grafana
- While the cluster is down, use `http://localhost:5006` on the PC

## First Start

Open it and choose a password. It asks only once, so do it right after deploying: until then, anyone on the tailnet could.

## Backups

The budgets are in `/srv/homecloud/actual`, on the VM's own disk, and go to AWS every night, [encrypted](../../backups/README.md). To get them back, see [Restoring](../../backups/README.md#actual). Each device that opened a budget has a copy too. For a file of your own, use **Settings → Export data** in Actual.
