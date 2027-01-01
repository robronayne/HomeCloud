# Grafana Helm Chart

Grafana monitoring dashboards for the Raspberry Pi Kubernetes cluster.

## Overview

This chart deploys Grafana with:
- Pre-configured Prometheus and Loki datasources
- Nine custom dashboards
- Access at https://grafana.homecloud.internal
- Persistent storage for dashboard configurations

## Prerequisites

1. **Kubernetes cluster running** (k3s)
2. **Helm 3.x installed**
3. **Prometheus deployed** in monitoring namespace
4. **[Loki](../loki/README.md) deployed** in monitoring namespace, for the logs and network dashboards

## Storage

Grafana uses the `local-path` storage class (k3s default), which dynamically provisions storage on whatever node the pod runs on. It does **not** require the master node SSD.

- **Size**: 512Mi. The database is about 1 MB, since the dashboards and datasource come from this chart
- **Storage Class**: `local-path`
- **Location**: `/var/lib/rancher/k3s/storage/` on the scheduled node

See [Storage Allocation](../README.md#storage-allocation) in the main helm README for cluster-wide storage planning.

## Installation

### Fresh Install

```bash
helm upgrade --install grafana ./helm/grafana -n monitoring --create-namespace
```

The chart automatically:
- Deploys Grafana with pre-configured dashboards
- Configures the Prometheus and Loki datasources
- Creates PersistentVolumeClaim for storage

### Upgrading Existing Deployment

```bash
helm upgrade grafana ./helm/grafana -n monitoring
```

## Configuration

### Admin Credentials

The login comes from the `grafana-login` item in Vaultwarden. The [cluster-secrets](../cluster-secrets/README.md) chart copies it into the `grafana-admin` secret, and the Grafana pod waits until that secret exists.

To change the password, edit the item in Vaultwarden, wait until the new value has synced (up to 20 minutes), then restart Grafana:

```bash
kubectl rollout restart -n monitoring deploy/grafana
```

Each start sets the password from the secret, so a password changed inside Grafana is overwritten. The username is only used when Grafana creates its database, so keep it as `admin`.

### Datasources

Grafana is pre-configured to connect to Prometheus and Loki:

```yaml
config:
  datasources:
    - name: Prometheus
      type: prometheus
      url: http://prometheus.monitoring.svc.cluster.local:9090
    - name: Loki
      type: loki
      url: http://loki.monitoring.svc.cluster.local:3100
```

### Dashboards

Nine dashboards are included:

1. **Raspberry Pi - Machine Metrics**
   - CPU temperature
   - CPU usage
   - System load average
   - Memory usage
   - Disk usage
   - Network traffic

2. **Kubernetes - Cluster Metrics**
   - Nodes online
   - Container CPU and memory usage
   - Resource usage by namespace
   - Network and disk I/O by namespace

3. **PostgreSQL - Database Metrics**
   - Database status
   - Active connections
   - Transactions per second
   - Tuple operations
   - Cache hit ratio
   - Table activity and scans

4. **Services - Logs**
   - Error and warning counts
   - Log lines over time by level and by service
   - The logs, with filters for service, job, level, and text

5. **Services - Health**
   - What is up, and the history of outages, from [Uptime Kuma](../uptime-kuma/README.md)
   - Restarts, scheduled jobs, certificates, and secrets
   - Garage requests and log delivery

6. **Network - Traffic**
   - Web requests by service, status, and response time
   - Tailscale devices, their addresses, and their traffic
   - Who sends web requests, and the most requested pages
   - DNS lookups and the busiest pods

7. **VM - Health**
   - Processor, memory, disks and network of the [WSL VM](../../../vm/README.md#monitoring)
   - Which of its services are up
   - Processor, memory and network of each container
   - The Immich and Papra backups: when each last worked, and their logs
   - Its errors and warnings

8. **Network - Security**
   - Suspicious activity, from [Falco](../falco/README.md)
   - Rules that something breaks, from [Kyverno](../kyverno/README.md)
   - Which services talk to each other, and connections that no rule allows, from [Cilium](../cilium/README.md)

9. **Services - Handrail**
   - Which buttons were pressed, each step, and how it ended
   - Why a button or a check failed, and [on which machine](../../handrail/README.md#logs)
   - What the Pis and the VM wrote down about it themselves

Traefik sees every Tailscale device as the same address, because the connection comes through the Tailscale pod. **Tailscale Devices** has their real addresses. In **Who Sends Web Requests**, tell them apart by browser or app.

## Accessing Grafana

Open https://grafana.homecloud.internal and use the `grafana-login` item in Vaultwarden. The name comes from the [networking chart](../networking/README.md).

### Via Port-Forward

If the name does not work, use kubectl port-forward:

```bash
kubectl port-forward -n monitoring svc/grafana 3000:3000
```

Then visit: http://localhost:3000

## Verification

### Check Deployment Status

```bash
# Check pods
kubectl get pods -n monitoring

# Check service
kubectl get svc -n monitoring
```

### View Dashboards

1. Access Grafana UI
2. Navigate to Dashboards
3. You should see nine dashboards:
   - Raspberry Pi - Machine Metrics
   - Kubernetes - Cluster Metrics
   - PostgreSQL - Database Metrics
   - Services - Logs
   - Services - Handrail
   - Services - Health
   - Network - Traffic
   - VM - Health
   - Network - Security

## Customization

### Disable Dashboards

```yaml
dashboards:
  machineMetrics:
    enabled: false  # Disable machine metrics dashboard
```

### Adjust Resources

```yaml
resources:
  limits:
    cpu: "1000m"
    memory: "1Gi"
  requests:
    cpu: "500m"
    memory: "512Mi"
```

## Troubleshooting

### Grafana Pod Not Starting

Check pod logs:

```bash
kubectl logs -n monitoring -l app.kubernetes.io/name=grafana
```

### Dashboards Not Appearing

1. Check ConfigMaps are created:
   ```bash
   kubectl get configmaps -n monitoring | grep dashboard
   ```

2. Verify dashboard provisioning:
   ```bash
   kubectl exec -n monitoring -it <grafana-pod> -- ls /var/lib/grafana/dashboards
   ```

### Cannot Connect to Prometheus

1. Verify Prometheus is running:
   ```bash
   kubectl get pods -n monitoring -l app.kubernetes.io/name=prometheus
   ```

2. Test connectivity from Grafana pod:
   ```bash
   kubectl exec -n monitoring -it <grafana-pod> -- wget -O- http://prometheus.monitoring.svc.cluster.local:9090/api/v1/status/config
   ```

## Uninstalling

```bash
# Uninstall chart
helm uninstall grafana -n monitoring
```

This also deletes the volume, with any users and dashboards made in the web page.

## Values Reference

See [STANDARDS.md](../STANDARDS.md) for complete values structure.

### Key Configuration Options

| Parameter | Description | Default |
|-----------|-------------|---------|
| `metadata.namespace` | Namespace for deployment | `monitoring` |
| `ingress.host` | Name Grafana is reached by | `grafana.homecloud.internal` |
| `config.adminSecretName` | Secret with the admin login | `grafana-admin` |
| `persistence.size` | Storage size | `512Mi` |

## Related Documentation

- [Helm Chart Standards](../STANDARDS.md)
- [Prometheus Chart](../prometheus/README.md)
- [Glance Chart](../glance/README.md), a one-page summary
- [Grafana Documentation](https://grafana.com/docs/)
