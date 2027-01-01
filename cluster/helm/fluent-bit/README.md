# Fluent Bit Helm Chart

[Fluent Bit](https://fluentbit.io/) runs on every node and sends the logs of every service to [Loki](../loki/README.md).

```
pods, k3s, SSH, fail2ban ──► Fluent Bit on each node ──► Loki ──► Garage (SSD)
PostgreSQL Pi ──► its own Fluent Bit, over HTTPS ─────►
WSL VM ──► its own Fluent Bit, over HTTPS ────────────►
```

A new service needs no setup. Its logs show up under its Helm release name.

## Installation

Loki goes first. Run this from `cluster/`:

```bash
helm upgrade --install fluent-bit ./helm/fluent-bit -n monitoring
```

The PostgreSQL Pi is not in Kubernetes, so Ansible installs Fluent Bit there. It needs the [networking](../networking/README.md) chart too:

```bash
cd ansible
ansible-playbook playbooks/deploy_fluent_bit.yaml
```

The [WSL VM](../../../vm/README.md#monitoring) has its own playbook. Run both again after changing [`files/tidy.lua`](./files/tidy.lua), which all of them use.

## Labels

Every line gets these, so you can search by them:

| Label | Example |
|---|---|
| `service` | `vaultwarden`, `k3s`, `ssh`, `postgresql` |
| `job` | The container, `access` for Traefik's log of web requests, or `host` for what [Handrail](../../handrail/README.md#logs) did on a Pi or the VM |
| `level` | `DEBUG`, `INFO`, `WARNING`, `ERROR`, or `UNKNOWN` if the line has none |
| `node` | `worker1`, or `vm` for the WSL VM |
| `namespace` | `vault`. Pods only |

## What Is Left Out

- **Scraper logs**, which Loki already copies from Garage
- **Web requests from Uptime Kuma** that worked. They would be most of the request log
- **Requests that Loki makes to Garage**, unless they fail
- **Known harmless lines** that repeat forever, listed in `tidy.lua`
- **Deliveries of logs** from the PostgreSQL Pi and the VM, in the request log
- **Passwords in SQL commands, and keys in web addresses**, which are replaced with `***`

## Troubleshooting

```bash
kubectl get pods -n monitoring -l app.kubernetes.io/name=fluent-bit -o wide
kubectl logs -n monitoring ds/fluent-bit
ssh pi@postgres.homecloud.internal journalctl -u fluent-bit -n 20
```

- **Loki was down**: nothing is lost. Each node remembers how far it has read, and continues from there
- **`401` on the PostgreSQL Pi**: the `loki-push` login changed. Run the playbook again
- **Certificate error on the PostgreSQL Pi**: the CA was replaced. Run the playbook again

## Values

| Value | Default | Purpose |
|-------|---------|---------|
| `config.systemdUnits` | k3s, SSH, fail2ban, Node Exporter | Services outside Kubernetes to read, on the k3s nodes |
| `config.loki.host` | `loki.monitoring.svc.cluster.local` | Where to send logs |
