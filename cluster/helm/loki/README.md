# Loki Helm Chart

[Loki](https://grafana.com/oss/loki/) stores the logs of every service for 14 days, so Grafana can search and chart them. The logs themselves are kept in [Garage](../garage/README.md), on the SSD.

```
every service ──► Fluent Bit ──────────────────────────► Loki ──► Garage bucket loki ──► Grafana
scrapers ──► Garage bucket argo-logs ──► importer ──────►
             (the original files)        (every 5 min)
```

[Fluent Bit](../fluent-bit/README.md) sends the logs of each service. The scrapers save theirs as files instead, which Loki cannot read from a bucket, so the `importer` container in the same pod copies in each new file. Garage deletes them after 14 days.

## Installation

Run these from `cluster/`. Garage goes first, because its chart writes the access keys to the `monitoring` namespace.

```bash
helm upgrade --install garage ./helm/garage -n storage
helm upgrade --install loki ./helm/loki -n monitoring
helm upgrade --install fluent-bit ./helm/fluent-bit -n monitoring
helm upgrade --install grafana ./helm/grafana -n monitoring
```

The first start creates the `loki` bucket, and imports the scraper files already in Garage. Then cap the bucket once, so that a service that floods its log cannot fill the SSD. Copy the ID from the first command, for the bucket with the local alias `loki`:

```bash
kubectl exec -n storage deploy/garage -- /garage bucket list
kubectl exec -n storage deploy/garage -- /garage bucket alias <id> loki
kubectl exec -n storage deploy/garage -- /garage bucket set-quotas loki --max-size 10GiB
```

## Reading Logs

Open the **Services - Logs** dashboard at https://grafana.homecloud.internal, and filter by service, job, level, or text. New scraper logs appear within 5 minutes of a job finishing.

For your own searches, use **Explore** in Grafana and choose **Loki**:

| Search | Finds |
|---|---|
| `{service="vaultwarden"}` | Everything from one service |
| `{service="traefik", job="access"} \| json` | Every web request |
| `{job="swell-scraper-hourly"}` | Everything from one job |
| `{level="ERROR"}` | Errors from every service |
| `{service=~".+"} \|= "46232"` | Lines that contain some text |
| `{level="ERROR"} \| json \| context_buoy_id="46232"` | Errors for one buoy |

Grafana is the only way to read logs. `https://loki.homecloud.internal` only accepts new ones, with the login in the `loki-push` secret. The PostgreSQL Pi uses it.

## Adding Logs

### From Another Scraper

The importer reads every file in the bucket named `<job>/<anything>.log`, with one JSON object per line:

```json
{"timestamp": "2026-12-28 04:32:29", "level": "ERROR", "message": "What happened", "context": {}}
```

Times are in UTC. A new scraper that uses the shared `Logger` class needs no changes here.

### From Another Service

Anything that runs in the cluster and writes to its console is already included. See the [Fluent Bit labels](../fluent-bit/README.md#labels).

## Alerts

Loki checks [`files/rules.yaml`](./files/rules.yaml) every minute, and sends alerts to your phone through Alertmanager. There is one, for wrong passwords, which [Handrail](../../handrail/README.md) explains. It covers every page with a login.

For a new page, enter a wrong password once and look at how it is logged. Behind Traefik, add its login path to the first search. On the VM, add `loginPaths` in the [`vm-services` chart](../vm-services/values.yaml).

## Storage

Logs are kept in the `loki` bucket in Garage, on the SSD, and deleted after 14 days. New lines wait on the node's microSD card for up to about 2 hours first. If you uninstall the chart, install it again and the logs in Garage are still there.

The scrapers' original files, in the `argo-logs` bucket, are deleted after 14 days too. Garage does that once a day. The importer container tells it to each time the pod starts.

`retention` in [`values.yaml`](./values.yaml) sets both.

### What Keeps Logs From Filling a Disk

| Where | Limit |
|---|---|
| Loki | 14 days, and 10 GB in total |
| One service that floods its log | 512 KB a second. The rest waits in Fluent Bit |
| Scraper files in Garage | 14 days |
| Each container on the Pis | 150 MB on the microSD card, then the oldest is replaced. Older files are compressed. Set by [`deploy_log_limits.yaml`](../../ansible/playbooks/deploy_log_limits.yaml) |
| k3s, SSH, and the system on the Pis | In memory only, gone after a restart |
| Each container on the VM | 250 MB, then the oldest is replaced |
| The system log of the VM | 14 days, and 2 GB |
| Pi-hole | 8 days of queries in its log, 30 days in its database |

Loki has every service for 14 days. The copies on the machines themselves are for when Loki is down. Each limit holds at least 7 days at the rates measured in December 2026:

| Service | 7 days, before compression |
|---|---|
| Readarr, while its setup was failing | 103 MB |
| Traefik | 54 MB |
| Garage | 19 MB |
| The main Flux controllers, External Secrets, Radarr, Argo Workflows | 2 to 9 MB |
| Every other container | Under 5 MB |
| Everything in Loki | 155 MB |

A new pod or container starts with an empty log on its machine, but Loki still has the old one.

You get an [alert](../ntfy/README.md) if something floods the logs, if old logs are not being deleted, or if any disk is over 85% full.

### Is 14 Days Right?

Space is not the limit. All services together write about 25 MB of logs a day before compression, so 14 days take well under 400 MB of the 222 GB free on the SSD. Even a year would fit in the bucket's 10 GB cap. To keep more, change `retention` in [`values.yaml`](./values.yaml). It cannot bring back what is already deleted.

To see the real size:

```bash
kubectl exec -n storage deploy/garage -- /garage bucket info loki
```

## Troubleshooting

```bash
kubectl get pods -n monitoring
kubectl logs -n monitoring deploy/loki -c importer
kubectl logs -n monitoring deploy/loki -c loki
```

- **Pod stuck in `CreateContainerConfigError`**: the `garage-creds` secret is missing. Upgrade the Garage chart
- **`Will retry`** in the importer log: Garage or Loki is not answering. Nothing is lost, and it continues when they are back. A few of these at startup are normal
- **`Loki refused some lines`** after a restart is normal. Each start sends the last 2 hours again, and Loki refuses the older lines, which it already has
- **Pod stuck in `Init`**: it is waiting for Garage, or could not create the bucket. Run `kubectl logs -n monitoring deploy/loki -c prepare`
- **`disk usage exceeded threshold`** in the Loki log: the node's card is over 90% full, and Loki takes no new logs until there is space

## Values

| Value | Default | Purpose |
|-------|---------|---------|
| `image.tag` | `3.7.11` | Loki version |
| `retention` | `14d` | How long logs are kept |
| `alertmanagerUrl` | Alertmanager in `monitoring` | Where alerts go |
| `garage.bucket` | `loki` | Bucket the logs are kept in |
| `ingress.host` | `loki.homecloud.internal` | Name that accepts logs from outside the cluster |
| `importer.bucket` | `argo-logs` | Bucket to read |
| `importer.service` | `scrapers` | `service` label for these logs |
| `importer.intervalSeconds` | `300` | Time between checks for new files |
| `persistence.size` | `512Mi` | Volume size |

## Uninstall

```bash
helm uninstall loki -n monitoring
```

This also deletes the volume, with any lines not yet sent to Garage. Everything in Garage is kept.
