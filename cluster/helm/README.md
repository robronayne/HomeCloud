# Helm Charts

This directory contains Helm charts for deploying services to the Raspberry Pi k3s cluster.

**[Flux](../flux/README.md) deploys these charts from `main`.** To change a service, edit its chart and push. The `helm upgrade` commands here and in each chart's README are for setting up a new cluster, or for a service that is paused in Flux.

## Documentation

- **[STANDARDS.md](./STANDARDS.md)** - Helm chart standardization guide and conventions
- **[HomeCloud Operator Chart](./homecloud-operator/README.md)** - Service entries, key reminders, maintenance windows, volume limits, and the VPN lockdown
- **[Networking Chart](./networking/README.md)** - Tailscale, service names, and HTTPS
- **[Prometheus Chart](./prometheus/README.md)** - Monitoring and metrics collection
- **[Grafana Chart](./grafana/README.md)** - Dashboards
- **[Loki Chart](./loki/README.md)** - Searchable logs
- **[Fluent Bit Chart](./fluent-bit/README.md)** - Sends every service's logs to Loki
- **[Uptime Kuma Chart](./uptime-kuma/README.md)** - Checks that every service is up
- **[ntfy Chart](./ntfy/README.md)** - Sends alerts to your phone
- **[Glance Chart](./glance/README.md)** - Home page with the health of everything
- **[Handrail Chart](./handrail/README.md)** - Explains alerts on your phone, with checks and buttons
- **[Argo Workflows Chart](./argo-workflows/README.md)** - Workflow orchestration and scheduling
- **[Garage Chart](./garage/README.md)** - Object storage
- **[Gluetun Chart](./gluetun/README.md)** - ProtonVPN gateway for what visits websites
- **[Vaultwarden Chart](./vaultwarden/README.md)** - Password manager
- **[Cluster Secrets Chart](./cluster-secrets/README.md)** - Copies secrets from Vaultwarden into Kubernetes
- **[Pi-hole Chart](./pihole/README.md)** - Blocks ads for devices on the home network
- **[FileBrowser Chart](./filebrowser/README.md)** - Uploads and downloads files from a web page
- **[Syncthing Chart](./syncthing/README.md)** - Keeps folders in sync between devices
- **[Portainer Chart](./portainer/README.md)** - Web page for managing Kubernetes
- **[Kyverno Chart](./kyverno/README.md)** - Refuses deployments that break a rule
- **[Cilium Chart](./cilium/README.md)** - Shows which services talk to each other
- **[Falco Chart](./falco/README.md)** - Warns about signs of a break-in
- **[Patching Chart](./patching/README.md)** - Updates the Pis every month, one at a time

## Quick Links

- [Installation](#installation)
- [Accessing Services](#accessing-services)
- [Managing Releases](#managing-releases)
- [Troubleshooting](#troubleshooting)

## Available Charts

### Prometheus
**Namespace:** `monitoring`  
**Description:** Monitoring system and time series database  
**Documentation:** [prometheus/README.md](./prometheus/README.md)

**Features:**
- Metrics collection from all cluster nodes
- PostgreSQL database monitoring
- Metrics from Kubernetes and most services
- Configurable scrape targets
- 15-day retention

### Grafana
**Namespace:** `monitoring`  
**Description:** Dashboards for machines, Kubernetes, PostgreSQL, services, network traffic, and logs  
**Documentation:** [grafana/README.md](./grafana/README.md)

### Loki
**Namespace:** `monitoring`  
**Description:** Log database for every service, stored in Garage for 14 days  
**Documentation:** [loki/README.md](./loki/README.md)

### Fluent Bit
**Namespace:** `monitoring`  
**Description:** Sends the logs of every pod, k3s, and SSH to Loki  
**Documentation:** [fluent-bit/README.md](./fluent-bit/README.md)

### Uptime Kuma
**Namespace:** `monitoring`  
**Description:** Checks every service once a minute, and keeps a history of outages  
**Documentation:** [uptime-kuma/README.md](./uptime-kuma/README.md)

### ntfy
**Namespace:** `monitoring`  
**Description:** Sends alerts to your phone, such as a Pi that is down or too hot  
**Documentation:** [ntfy/README.md](./ntfy/README.md)

### Glance
**Namespace:** `monitoring`  
**Description:** Home page with the health of the cluster, Tailscale, and every service  
**Documentation:** [glance/README.md](./glance/README.md)

### Handrail
**Namespace:** `monitoring`  
**Description:** Explains alerts on your phone, with checks for the cause and buttons for the repair  
**Documentation:** [handrail/README.md](./handrail/README.md)

### Argo Workflows
**Namespace:** `argo`  
**Description:** Workflow orchestration engine  
**Documentation:** [argo-workflows/README.md](./argo-workflows/README.md)

**Features:**
- Scheduled workflow execution
- Hourly web scraping jobs
- Log storage in Garage
- Workflow artifact management

### Garage
**Namespace:** `storage`  
**Description:** S3-compatible object storage  
**Documentation:** [garage/README.md](./garage/README.md)

**Features:**
- Scraper files, and the logs in Loki, on the master SSD
- Access keys generated at install

### Apps
**Namespace:** `apps`  
**Description:** FileBrowser and Syncthing

**Features:**
- All data on the master SSD
- No internet access

### Portainer
**Namespace:** `portainer`  
**Description:** Web page for managing everything in Kubernetes  
**Documentation:** [portainer/README.md](./portainer/README.md)

### Kyverno
**Namespace:** `kyverno`  
**Description:** Checks everything that is deployed, and refuses what breaks a rule  
**Documentation:** [kyverno/README.md](./kyverno/README.md)

### Cilium
**Namespace:** `kube-system`  
**Description:** Shows which services talk to each other, and can limit who reaches the sensitive ones  
**Documentation:** [cilium/README.md](./cilium/README.md)

### Falco
**Namespace:** `falco`  
**Description:** Watches every program on the Pis for signs of a break-in  
**Documentation:** [falco/README.md](./falco/README.md)

## Prerequisites

1. **Kubernetes cluster running** (k3s on Raspberry Pi cluster)
2. **Helm installed** on the master node
3. **kubectl configured** with cluster access
4. **SSD mounted on master** (for Garage and the apps)

### Mount SSD for S3 Storage on Master Node

Before deploying Garage or the apps, mount the SSD:

```bash
cd ansible
ansible-playbook playbooks/deploy_s3_storage.yaml
```

This mounts the largest available drive to `/mnt/ssd` on the master node and creates a folder on it for Garage and each app.

## Storage Allocation

### Current Storage Usage

| Deployment | Namespace | Size | Storage Class | Node Affinity |
|------------|-----------|------|---------------|---------------|
| Garage | `storage` | No limit | None (hostPath) | Master (SSD) |
| FileBrowser, Syncthing | `apps` | No limit | None (hostPath) | Master (SSD) |
| Prometheus | `monitoring` | 3Gi | `local-path` | Any, prefers workers |
| Grafana | `monitoring` | 512Mi | `local-path` | Any, prefers workers |
| Loki | `monitoring` | 512Mi, and up to 10 GB in Garage | `local-path` | Any, prefers workers |
| Uptime Kuma | `monitoring` | 512Mi | `local-path` | Any, prefers workers |
| Vaultwarden | `vault` | 512Mi | `local-path` | Any, prefers workers |
| Pi-hole | `dns` | 512Mi | `local-path` | Any, prefers workers |
| Portainer | `portainer` | 512Mi | `local-path` | Any, prefers workers |

Garage and the apps share the 256 GB SSD, each in its own folder under `/mnt/ssd`. Everything else goes on the 32 GB microSD cards. The operating system and container images use those too, even for apps with data on the SSD.

### Storage Classes

- **`local-path`**: k3s default dynamic provisioner. Stores data on whatever node the pod runs on at `/var/lib/rancher/k3s/storage/`.
  - **The data stays on that one card.** The pod can then only run on that node, and if the card fails the data is lost.
  - **Sizes are not enforced.** A service can write past its request, so set a limit in the service too, as Prometheus does with `retention.size`.
  - **Sizes cannot be changed later.** The claim has to be deleted, which deletes its data, and created again.

### Check Available Storage

**Master node SSD (Garage and the apps):**
```bash
ssh pi@master "df -h /mnt/ssd; sudo du -sh /mnt/ssd/*"
```

**All PVs and PVCs:**
```bash
kubectl get pv,pvc -A
```

**Storage by node:**
```bash
# Check local-path storage on each node
ansible all -m shell -a "df -h /var/lib/rancher/k3s/storage 2>/dev/null || echo 'No k3s storage'"
```

### Planning New Deployments

Before adding new deployments with persistent storage:

1. Check current PV/PVC usage with `kubectl get pv,pvc -A`
2. Verify available disk space on target nodes
3. Choose appropriate storage class:
   - Use `local-path` for general workloads (dynamic provisioning)
   - Use a folder on the SSD for large files, or data you cannot lose. Add it to the [s3_storage role](../ansible/roles/s3_storage/tasks/main.yaml), and tie the pod to the master as [Syncthing](./syncthing/values.yaml) does
4. Avoid images over about 1 GB. Unpacking one can keep the disk busy for minutes
5. Give each image a version and each container a memory limit. [Kyverno](./kyverno/README.md#the-rules) refuses some of what is missing, and reports the rest
6. Request only what the service needs, and do not tie it to the master unless it uses the SSD

### Backing Up the Apps

The files of FileBrowser and Syncthing go to AWS every night, encrypted, together with the database of Kubernetes. See [Backups](../../backups/README.md), also for [getting them back](../../backups/README.md#filebrowser-and-syncthing). [Vaultwarden](./vaultwarden/README.md#backups) has its own backup.

**A new app with a folder on the SSD** is not in it by itself. Add a line for it to `backup_jobs` in [`host_vars/master.yaml`](../ansible/host_vars/master.yaml), and run `deploy_backups.yaml`.

## Installation

**Important**: The charts do not create their own namespaces. Install each one with `-n <namespace> --create-namespace`, as shown below.

### Fresh Install

For a brand new cluster or first-time deployment:

#### 1. Install Argo Workflows CRDs

CRDs must be installed before deploying Argo Workflows:

```bash
cd helm/argo-workflows
kubectl apply -k ./.crds/
```

Verify CRDs are installed:

```bash
kubectl get crds | grep argoproj.io
```

#### 2. Deploy the HomeCloud Operator

The other charts use the kinds it adds, so it comes first. It also decides which pods reach the internet directly, and which only through the VPN:

```bash
kubectl apply -f ../../flux/releases/namespaces.yaml
kubectl create namespace external-secrets
cd ../..
helm upgrade --install homecloud-operator ./helm/homecloud-operator -n homecloud --wait
```

See its [README](./homecloud-operator/README.md#installation). Then deploy Prometheus:

```bash
helm upgrade --install prometheus ./helm/prometheus -n monitoring --create-namespace
```

#### 3. Deploy Grafana

```bash
helm upgrade --install grafana ./helm/grafana -n monitoring
```

The pod waits for its admin login, which arrives in step 8.

#### 4. Deploy Argo Workflows

```bash
helm upgrade --install argo-workflows ./helm/argo-workflows -n argo --create-namespace
```

This deploys:
- Argo Workflows controller
- Scheduled CronWorkflows, which need Garage before they can run

#### 5. Deploy Garage

```bash
helm upgrade --install garage ./helm/garage -n storage --create-namespace
```

This deploys:
- Garage object storage with the `argo-logs` bucket
- The access keys, in the `storage`, `argo`, `monitoring`, and `vault` namespaces

Then deploy Loki, which keeps its logs in Garage, and Fluent Bit, which sends them:

```bash
helm upgrade --install loki ./helm/loki -n monitoring
helm upgrade --install fluent-bit ./helm/fluent-bit -n monitoring
```

Cap the size of Loki's bucket too, as shown in the [Loki README](./loki/README.md#installation).

#### 6. Deploy Gluetun

The scrapers reach the internet only through this proxy. It needs a ProtonVPN key, so follow the [Gluetun README](./gluetun/README.md).

#### 7. Deploy Networking

Tailscale, the `homecloud.internal` names, and HTTPS with cert-manager. Vaultwarden needs it, so follow the [Networking README](./networking/README.md) first.

#### 8. Deploy Vaultwarden and Cluster Secrets

Follow the [Vaultwarden README](./vaultwarden/README.md), then the [Cluster Secrets README](./cluster-secrets/README.md). To bring back the passwords of an earlier cluster, follow [Getting the Passwords Back](vaultwarden/restore.md) in between.

#### 9. Deploy Pi-hole

Follow the [Pi-hole README](./pihole/README.md), which also covers setting up your devices.

#### 10. Deploy the Apps

[FileBrowser](./filebrowser/README.md) and [Syncthing](./syncthing/README.md). Each needs a login in Vaultwarden first.

#### 11. Deploy ntfy, Uptime Kuma, and Glance

```bash
helm upgrade --install ntfy ./helm/ntfy -n monitoring
helm upgrade --install uptime-kuma ./helm/uptime-kuma -n monitoring
helm upgrade --install glance ./helm/glance -n monitoring
```

Then save the [Uptime Kuma password](./uptime-kuma/README.md#logging-in) in Vaultwarden, and [set up your phone](./ntfy/README.md#setting-up-an-iphone).

#### 12. Send Logs From the PostgreSQL Pi

```bash
cd ansible
ansible-playbook playbooks/deploy_fluent_bit.yaml
```

#### 13. Deploy Portainer and Flux

Follow the [Portainer README](./portainer/README.md), then the [Flux README](../flux/README.md). From then on, Flux deploys every chart, including [Kyverno](./kyverno/README.md), [Cilium](./cilium/README.md) and [Falco](./falco/README.md).

### Upgrading Existing Deployments

Push the change to `main`, and Flux deploys it. For a service that is paused in Flux, `--reset-then-reuse-values` keeps the image version it is running:

```bash
# Upgrade Prometheus
helm upgrade prometheus ./helm/prometheus -n monitoring --reset-then-reuse-values

# Upgrade Argo Workflows
helm upgrade argo-workflows ./helm/argo-workflows -n argo --reset-then-reuse-values
```

If CRDs need updating:

```bash
kubectl apply -k ./helm/argo-workflows/.crds/
```

## Accessing Services

| Service | Address |
|---|---|
| Glance, the home page | https://glance.homecloud.internal |
| Handrail, for alerts | https://handrail.homecloud.internal |
| Uptime Kuma | https://uptime-kuma.homecloud.internal |
| ntfy | https://ntfy.homecloud.internal |
| Vaultwarden | https://vaultwarden.homecloud.internal |
| Grafana | https://grafana.homecloud.internal |
| Prometheus | https://prometheus.homecloud.internal |
| Garage S3 API | https://garage.homecloud.internal |
| Pi-hole | https://pihole.homecloud.internal/admin |
| FileBrowser | https://filebrowser.homecloud.internal |
| Syncthing | https://syncthing.homecloud.internal |
| Portainer | https://portainer.homecloud.internal |

These need Tailscale, at home and away. Pi-hole's ad blocking does not, only its web page. See the [networking README](./networking/README.md). The [Garage README](./garage/README.md) shows how to get the access keys and read logs.

Pods inside the cluster keep using internal names, such as `http://prometheus.monitoring.svc.cluster.local:9090`.

### Argo Workflows

View workflows using kubectl:

```bash
# List all workflows
kubectl get workflows -n argo

# List scheduled workflows
kubectl get cronworkflows -n argo

# View workflow logs
argo logs -n argo <workflow-name>
```

## Managing Releases

### List Installed Releases

```bash
helm list -A
```

### Upgrade a Release

See [Upgrading Existing Deployments](#upgrading-existing-deployments) above.

### Rollback a Release

Revert the commit on `main`. In an emergency, pause the service in [Flux](../flux/README.md#changing-a-service), then roll back to a previous revision:

```bash
# View release history
helm history argo-workflows

# Rollback to specific revision
helm rollback argo-workflows <revision-number>

# Rollback Prometheus
helm rollback prometheus <revision-number>
```

### Uninstall a Release

```bash
# Uninstall Prometheus
helm uninstall prometheus -n monitoring

# Uninstall Argo Workflows
helm uninstall argo-workflows
```

### Delete CRDs (if needed)

CRDs are not removed by `helm uninstall`. To fully remove:

```bash
kubectl delete -k helm/argo-workflows/.crds/
```

## Verifying Deployments

### Check Pod Status

```bash
# Argo namespace
kubectl get pods -n argo

# Monitoring namespace
kubectl get pods -n monitoring
```

### Check Persistent Volumes

```bash
kubectl get pv,pvc -A
```

### View Logs

```bash
# Prometheus logs
kubectl logs -n monitoring -l app.kubernetes.io/name=prometheus

# Argo controller logs
kubectl logs -n argo -l app.kubernetes.io/component=controller

# Garage logs
kubectl logs -n storage deploy/garage
```

## Troubleshooting

### Garage Pod Stuck in ContainerCreating

The pod waits until `/mnt/ssd/garage` exists. Check the SSD is mounted, then rerun the storage playbook:

```bash
ssh pi@master "df -h /mnt/ssd"
cd ansible && ansible-playbook playbooks/deploy_s3_storage.yaml
```

### Argo CRD Issues

If workflows fail to create:

```bash
kubectl get crds | grep argoproj.io
```

Re-apply CRDs if missing:

```bash
kubectl apply -k helm/argo-workflows/.crds/
```

### Bucket Creator Job Already Exists

If you see "job already exists" error during upgrade:

```bash
kubectl delete job -n argo -l helm.sh/hook
helm upgrade argo-workflows ./helm/argo-workflows -n argo
```
