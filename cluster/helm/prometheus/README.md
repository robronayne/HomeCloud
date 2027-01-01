# Prometheus Helm Chart

Prometheus monitoring system and time series database for the Raspberry Pi Kubernetes cluster.

## Overview

This chart deploys Prometheus with:
- Metrics collection from all cluster nodes (Node Exporter)
- PostgreSQL database monitoring (PostgreSQL Exporter)
- Pod, deployment, scheduled job, and secret status (kube-state-metrics)
- Metrics from Traefik, Tailscale, Uptime Kuma, Garage, Loki, Fluent Bit, CoreDNS, and cert-manager
- Configurable scrape targets
- Persistent storage for metrics
- 15-day retention policy, capped at 2.5 GB

## Prerequisites

1. **Kubernetes cluster running** (k3s)
2. **Helm 3.x installed**
3. **Node Exporter running** on all nodes
4. **PostgreSQL Exporter running** on postgres host
5. **CoreDNS configured** for hostname resolution

### Install Exporters via Ansible

```bash
cd ../../ansible

# Deploy Node Exporter to all nodes
ansible-playbook playbooks/deploy_node_exporter.yaml

# Deploy PostgreSQL Exporter to postgres host
ansible-playbook playbooks/deploy_postgres_exporter.yaml
```

## Installation

### Fresh Install

For a brand new cluster or first-time deployment:

```bash
helm upgrade --install prometheus ./helm/prometheus -n monitoring --create-namespace
```

The chart automatically:
- Deploys Prometheus server with configured scrape targets
- Creates a PersistentVolumeClaim for the metrics
- Configures service for cluster access

### Upgrading Existing Deployment

After modifying `values.yaml` or templates:

```bash
helm upgrade prometheus ./helm/prometheus -n monitoring
```

### Custom Installation

Override values during installation:

```bash
helm upgrade --install prometheus ./helm/prometheus -n monitoring --create-namespace \
  --set resources.limits.memory=4Gi \
  --set retention.time=10d
```

## Configuration

### Scrape Targets

Configured in `values.yaml`:

```yaml
config:
  scrapeConfigs:
    - jobName: prometheus
      targets:
        - localhost:9090
    
    - jobName: raspberry-pi-nodes
      targets:
        - master:9100
        - worker1:9100
        - worker2:9100
        - worker3:9100
        - postgres:9100
    
    - jobName: postgres
      targets:
        - postgres:9187
```

Services in the cluster are listed under `podScrapeConfigs`. Prometheus finds their pods by label, so their addresses can change:

```yaml
config:
  podScrapeConfigs:
    - jobName: garage
      namespace: storage
      podLabel: app.kubernetes.io/name=garage
      port: 3903
      keepMetrics: api_s3_.*|block_.*
```

`keepMetrics` is optional, and saves space by dropping everything else. `basicAuthSecret` is for services that need a login, such as Uptime Kuma. Its secret can arrive later, and Prometheus starts without it.

### Alerts

Alertmanager, in this chart, sends alerts to your phone through [ntfy](../ntfy/README.md). They cover the Pis, disks, certificates, security, and the backups of the [WSL VM](../../../vm/photos/README.md#watching-the-backups) and [Vaultwarden](../vaultwarden/README.md#backups). The rules are in [`files/alerts.yaml`](./files/alerts.yaml). It also sends each alert to [Handrail](../../handrail/README.md), which keeps the history.

Reminders about passwords and keys that expire, and alerts about full volumes and the VPN lockdown, come from [homecloud-operator](../homecloud-operator/README.md).

While you work on a Pi, open a [`MaintenanceWindow`](../homecloud-operator/README.md#maintenancewindow), so that you do not get alerts about it.

### Storage Configuration

```yaml
persistence:
  enabled: true
  storageClass: "local-path"
  size: 3Gi

retention:
  time: 15d
  size: 2500MB
```

Prometheus writes its database to the volume, which is on the microSD card of the node it runs on. At about 115 MB a day, 15 days take about 2 GB. `retention.size` deletes the oldest metrics early if that grows, because `local-path` does not enforce `persistence.size`. If that is not enough, its [`VolumeBudget`](../homecloud-operator/README.md#volumebudget) stops Prometheus at 4 GB, before the card is full. To keep more, raise both sizes, following [Storage Classes](../README.md#storage-classes).

### Resource Limits

```yaml
resources:
  limits:
    cpu: "1000m"
    memory: "2Gi"
  requests:
    cpu: "500m"
    memory: "1Gi"
```

## Verification

### Check Deployment Status

```bash
# Check pods
kubectl get pods -n monitoring

# Check services
kubectl get svc -n monitoring

# Check PV/PVC
kubectl get pv,pvc -n monitoring
```

### Verify Scrape Targets

```bash
# Port-forward to Prometheus
kubectl port-forward -n monitoring svc/prometheus 9090:9090

# Check targets via API
curl http://localhost:9090/api/v1/targets | jq '.data.activeTargets[] | {instance: .labels.instance, health: .health}'
```

## Accessing Prometheus

Open https://prometheus.homecloud.internal. The name comes from the [networking chart](../networking/README.md). There is no login, so anyone on the home network can read the metrics.

### Port-Forward

```bash
kubectl port-forward -n monitoring svc/prometheus 9090:9090
```

Then visit: http://localhost:9090

### Internal Cluster Access

From within the cluster:
```
http://prometheus.monitoring.svc.cluster.local:9090
```

## Usage Examples

### Query All Targets Status

```promql
up
```

Every line should end in `1`. Some of the output:
```
up{instance="postgres:9187", job="postgres"} 1
up{instance="postgres:9100", job="raspberry-pi-nodes"} 1
up{instance="master:9100", job="raspberry-pi-nodes"} 1
up{instance="worker1:9100", job="raspberry-pi-nodes"} 1
up{instance="worker2:9100", job="raspberry-pi-nodes"} 1
up{instance="worker3:9100", job="raspberry-pi-nodes"} 1
up{instance="localhost:9090", job="prometheus"} 1
```

### Node CPU Usage

```promql
100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)
```

### PostgreSQL Connections

```promql
pg_stat_database_numbackends{datname="surf_analytics"}
```

### Memory Usage

```promql
node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes * 100
```

## Upgrading

### Update Configuration

Modify `values.yaml` and upgrade:

```bash
helm upgrade prometheus . -n monitoring
```

### Add New Scrape Target

Edit `values.yaml`:

```yaml
config:
  scrapeConfigs:
    - jobName: my-app
      targets:
        - my-app:8080
```

For a pod, add it to `podScrapeConfigs` instead, as shown in [Scrape Targets](#scrape-targets).

Then upgrade:

```bash
helm upgrade prometheus . -n monitoring
```

## Troubleshooting

### Targets Not Showing Up

1. Check CoreDNS is resolving hostnames:
   ```bash
   kubectl exec -n monitoring deployment/prometheus -- nslookup postgres
   ```

2. Verify exporters are running:
   ```bash
   ssh postgres 'systemctl status node_exporter postgres_exporter'
   ```

3. Check Prometheus logs:
   ```bash
   kubectl logs -n monitoring -l app.kubernetes.io/name=prometheus
   ```

### PVC Pending

If using existing PVC, ensure it exists:
```bash
kubectl get pvc -n monitoring
```

### High Memory Usage

Increase resource limits:
```yaml
resources:
  limits:
    memory: "4Gi"
```

## Uninstalling

```bash
helm uninstall prometheus -n monitoring
```

This also deletes the volume and all the metrics in it.

## Values Reference

See [STANDARDS.md](../STANDARDS.md) for complete values structure.

### Key Configuration Options

| Parameter | Description | Default |
|-----------|-------------|----------|
| `metadata.namespace` | Namespace for deployment | `monitoring` |
| `deployment.replicaCount` | Number of replicas | `1` |
| `resources.limits.memory` | Memory limit | `2Gi` |
| `retention.time` | Metrics retention period | `15d` |
| `retention.size` | Oldest metrics are deleted past this size | `2500MB` |
| `persistence.size` | Storage size | `3Gi` |
| `config.scrapeInterval` | Scrape interval | `15s` |

## Related Documentation

- [Helm Chart Standards](../STANDARDS.md)
- [Prometheus Documentation](https://prometheus.io/docs/)
- [PromQL Query Language](https://prometheus.io/docs/prometheus/latest/querying/basics/)
