# Loki Helm Chart

[Loki](https://grafana.com/oss/loki/) stores logs so Grafana can search and chart them. For now it holds the scraper logs from [Garage](../garage/README.md), and other services can be added.

```
scrapers ──► Garage bucket argo-logs ──► importer ──► Loki ──► Grafana
             (the original files)        (every 5 min)
```

Loki cannot read log files from a bucket, so the `importer` container in the same pod copies in each new file. The files in Garage are never changed.

## Installation

Run these from `cluster/`. Garage goes first, because its chart writes the access keys to the `monitoring` namespace.

```bash
helm upgrade --install garage ./helm/garage -n storage
helm upgrade --install loki ./helm/loki -n monitoring
helm upgrade --install grafana ./helm/grafana -n monitoring
```

The first start imports every file already in the bucket.

## Reading Logs

Open the **Logs** dashboard at https://grafana.homecloud.internal, and filter by service, job, level, or text. New scraper logs appear within 5 minutes of a job finishing.

For your own searches, use **Explore** in Grafana and choose **Loki**:

| Search | Finds |
|---|---|
| `{service="scrapers"}` | Everything from one service |
| `{job="swell-scraper-hourly"}` | Everything from one job |
| `{level="ERROR"}` | Errors from every service |
| `{service=~".+"} \|= "46232"` | Lines that contain some text |
| `{level="ERROR"} \| json \| context_buoy_id="46232"` | Errors for one buoy |

Loki has no login and no address outside the cluster, so Grafana is the way in.

## Adding Logs

### From Another Scraper

The importer reads every file in the bucket named `<job>/<anything>.log`, with one JSON object per line:

```json
{"timestamp": "2026-12-28 04:32:29", "level": "ERROR", "message": "What happened", "context": {}}
```

Times are in UTC. A new scraper that uses the shared `Logger` class needs no changes here.

### From Another Service

Send its logs to `http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/push` with a `service` label, and it appears in the dashboard's **Service** filter. Add a `level` label (`INFO`, `WARNING`, or `ERROR`) for the counts and colors. `job` is optional, and the lines can be JSON or plain text.

## Storage

Loki's data is on the microSD card of the node it runs on. Logs are deleted from Loki after a year, set by `retention_period` in [`files/loki.yaml`](./files/loki.yaml). Garage keeps the original files.

If the card fails or you uninstall the chart, install it again and everything still in Garage is imported again.

## Troubleshooting

```bash
kubectl get pods -n monitoring
kubectl logs -n monitoring deploy/loki -c importer
kubectl logs -n monitoring deploy/loki -c loki
```

- **Pod stuck in `CreateContainerConfigError`**: the `garage-creds` secret is missing. Upgrade the Garage chart
- **`Will retry`** in the importer log: Garage or Loki is not answering. Nothing is lost, and it continues when they are back. A few of these at startup are normal
- **`Loki refused some lines`** after a restart is normal. Each start sends the last 2 hours again, and Loki refuses the older lines, which it already has
- **`disk usage exceeded threshold`** in the Loki log: the node's card is over 90% full, and Loki takes no new logs until there is space

## Values

| Value | Default | Purpose |
|-------|---------|---------|
| `image.tag` | `3.7.11` | Loki version |
| `importer.bucket` | `argo-logs` | Bucket to read |
| `importer.service` | `scrapers` | `service` label for these logs |
| `importer.intervalSeconds` | `300` | Time between checks for new files |
| `persistence.size` | `512Mi` | Volume size |

## Uninstall

```bash
helm uninstall loki -n monitoring
```

This also deletes the volume. The files in Garage are kept.
