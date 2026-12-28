# Argo Workflows Helm Chart

Workflow orchestration engine for scheduling and executing parallel jobs on Kubernetes.

## Overview

This chart deploys:
- Argo Workflows controller for workflow orchestration
- Scheduled CronWorkflows for hourly data scraping
- RBAC resources with service accounts

## Prerequisites

1. **Kubernetes cluster running** (k3s)
2. **Helm 3.x installed**
3. **SSD mounted on master node** at `/mnt/ssd`
4. **Argo Workflows CRDs installed**
5. **Garage deployed** from [`../garage`](../garage/README.md) before the first scheduled run. Install it after this chart, since it writes its access keys to the `argo` namespace
6. **Docker Hub pull secret**, since the web scraper image is private

### Create the Docker Hub Pull Secret

Do this by hand only on a new cluster. Once [cluster-secrets](../cluster-secrets/README.md) is installed, the login comes from the `dockerhub-login` item in Vaultwarden, so change the token there.

Create a **Read-only** access token at https://app.docker.com/settings/personal-access-tokens, then:

```bash
kubectl create namespace argo  # skip if it exists
printf "Docker Hub token: "; read -rs HUB_TOKEN; echo
kubectl create secret docker-registry dockerhub -n argo \
  --docker-username=robronayne --docker-password="$HUB_TOKEN"
unset HUB_TOKEN
```

### Mount SSD Storage

Deploy via Ansible:

```bash
cd ../../ansible
ansible-playbook playbooks/deploy_s3_storage.yaml
```

## Installation

### Fresh Install

For a brand new cluster or first-time deployment:

#### Step 1: Install CRDs

CRDs must be installed before the Helm chart:

```bash
cd helm/argo-workflows
kubectl apply -k ./.crds/
```

Verify:

```bash
kubectl get crds | grep argoproj.io
```

Expected output:
```
cronworkflows.argoproj.io
workflows.argoproj.io
workflowtemplates.argoproj.io
clusterworkflowtemplates.argoproj.io
```

#### Step 2: Deploy Chart

```bash
helm upgrade --install argo-workflows . -n argo --create-namespace
```

The chart automatically:
- Deploys Argo Workflows controller
- Deploys scheduled CronWorkflows

### Upgrading Existing Deployment

After modifying `values.yaml` or templates:

```bash
helm upgrade argo-workflows . -n argo
```

If CRDs need updating:

```bash
kubectl apply -k ./.crds/
```

### Custom Installation

Override values:

```bash
helm upgrade --install argo-workflows . -n argo --create-namespace \
  --set controller.replicaCount=2 \
  --set workflows.hourly.schedule="0 */2 * * *"
```

## Configuration

### Workflow Schedules

Configured in `values.yaml`:

```yaml
workflows:
  hourly:
    enabled: true
    schedule: "0 * * * *"
    timezone: "America/Los_Angeles"
    
    jobs:
      - name: swell-scraper-hourly
        enabled: true
      - name: wind-scraper-hourly
        enabled: true
```

### Log Storage

Workflows upload their logs to the `argo-logs` bucket in [Garage](../garage/README.md). The `logStorage` values set the endpoint and the secret that holds the access keys.

### Controller Resources

```yaml
controller:
  resources:
    limits:
      cpu: "500m"
      memory: "512Mi"
    requests:
      cpu: "250m"
      memory: "256Mi"
```

## Verification

### Check Deployment Status

```bash
# Check all resources
kubectl get all -n argo

# Check CronWorkflows
kubectl get cronworkflows -n argo

# Check workflows
kubectl get workflows -n argo
```

### Verify Log Uploads

```bash
kubectl exec -n storage deploy/garage -- /garage bucket info argo-logs
```

The [Garage README](../garage/README.md) shows how to read the logs.

## Managing Workflows

### View Workflows

```bash
# List all workflows
kubectl get workflows -n argo

# List CronWorkflows
kubectl get cronworkflows -n argo

# Describe a workflow
kubectl describe workflow <workflow-name> -n argo
```

### View Workflow Logs

```bash
# Using kubectl
kubectl logs -n argo <workflow-pod-name>

# Using argo CLI (if installed)
argo logs -n argo <workflow-name>
```

### Trigger Manual Workflow

```bash
argo submit -n argo --from cronworkflow/swell-scraper-hourly
```

## Adding New Workflows

### 1. Update values.yaml

```yaml
workflows:
  daily:
    enabled: true
    schedule: "0 0 * * *"
    timezone: "America/Los_Angeles"
    
    jobs:
      - name: daily-cleanup
        enabled: true
```

### 2. Create Workflow Template

Create `templates/workflows/daily.yaml` following the pattern in `hourly.yaml`.

### 3. Deploy

```bash
helm upgrade argo-workflows . -n argo
```

## Troubleshooting

### CronWorkflow Not Running

1. Check CronWorkflow status:
   ```bash
   kubectl describe cronworkflow <name> -n argo
   ```

2. Check controller logs:
   ```bash
   kubectl logs -n argo -l app.kubernetes.io/component=controller
   ```

3. Verify schedule syntax:
   ```bash
   kubectl get cronworkflow <name> -n argo -o yaml | grep schedule
   ```

### Workflow Fails

1. Check workflow status:
   ```bash
   kubectl get workflow <name> -n argo
   ```

2. View logs:
   ```bash
   kubectl logs -n argo <workflow-pod-name>
   ```

3. Check image pull:
   ```bash
   kubectl describe pod <workflow-pod-name> -n argo
   ```

## Upgrading

### Update Workflow Configuration

```bash
# Edit values.yaml
vim values.yaml

# Upgrade
helm upgrade argo-workflows . -n argo
```

### Update CRDs

```bash
kubectl apply -k ./.crds/
```

## Uninstalling

```bash
# Uninstall chart
helm uninstall argo-workflows

# Remove CRDs (optional)
kubectl delete -k ./.crds/
```

## Values Reference

See [STANDARDS.md](../STANDARDS.md) for complete values structure.

### Key Configuration Options

| Parameter | Description | Default |
|-----------|-------------|----------|
| `metadata.namespace` | Namespace for deployment | `argo` |
| `controller.replicaCount` | Controller replicas | `1` |
| `workflows.hourly.schedule` | Cron schedule | `0 * * * *` |
| `workflows.hourly.timezone` | Timezone for schedules | `America/Los_Angeles` |

## Components

### Argo Workflows Controller
- Orchestrates workflow execution
- Manages CronWorkflows
- Handles workflow lifecycle

### Scheduled Workflows
- **swell-scraper-hourly**: Hourly swell data collection
- **wind-scraper-hourly**: Hourly wind data collection

## Related Documentation

- [Helm Chart Standards](../STANDARDS.md)
- [Argo Workflows Documentation](https://argoproj.github.io/argo-workflows/)
- [Garage Chart](../garage/README.md)

## Notes

- **Argo UI**: Not deployed in this configuration
- **Logging**: Workflows upload logs to Garage via boto3
- **Searching logs**: In Grafana, through [Loki](../loki/README.md)
