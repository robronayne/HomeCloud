# Raspberry Pi Cluster

A five-node Raspberry Pi cluster running [k3s](https://k3s.io/). It hosts S3-compatible object storage, monitoring, and scheduled data-collection workflows. PostgreSQL runs bare metal on a dedicated node.

## Nodes

| Host | Role |
|------|------|
| `master` | k3s control plane. SSD mounted at `/mnt/ssd` for the data of k3s, Garage and the apps. Runs those pods too |
| `worker1`–`worker3` | k3s workers. Run most pods, and keep their data on the microSD cards |
| `postgres` | PostgreSQL (not in Kubernetes), Node Exporter, PostgreSQL Exporter, Fluent Bit |

## What Runs Here

| Service | Namespace | Deployed by | Purpose |
|---------|-----------|-------------|---------|
| PostgreSQL | bare metal | Ansible | `surf_analytics` (ingested swell and wind data), and the history of Handrail |
| Garage | `storage` | Helm | S3-compatible storage for logs (on the master SSD) |
| Prometheus | `monitoring` | Helm | Machine, Kubernetes, PostgreSQL, and service metrics with 15-day retention |
| Grafana | `monitoring` | Helm | Machine, Kubernetes, PostgreSQL, service, network, and log dashboards |
| Loki | `monitoring` | Helm | Searchable logs from every service, kept in Garage for 14 days |
| Fluent Bit | `monitoring`, and bare metal on `postgres` | Helm, Ansible | Sends logs to Loki |
| Uptime Kuma | `monitoring` | Helm | Checks that every service is up |
| ntfy, Alertmanager | `monitoring` | Helm | Alerts on your phone |
| Glance | `monitoring` | Helm | Home page with the health of everything |
| Handrail | `monitoring` | Helm, Ansible | Explains alerts on your phone, with checks and buttons |
| Tailscale | `networking` | Helm | Access from anywhere, `homecloud.internal` names, and HTTPS |
| Pi-hole | `dns` | Helm | Blocks ads for devices on the home network, without Tailscale |
| Gluetun | `vpn` | Helm | ProtonVPN proxy for the scrapers, and the website icons of Vaultwarden |
| Vaultwarden | `vault` | Helm | Password manager, and the source of the cluster's secrets. Backed up every night |
| External Secrets | `external-secrets` | Helm | Copies secrets from Vaultwarden into Kubernetes |
| FileBrowser | `apps` | Helm | Uploads and downloads files from a web page |
| Syncthing | `apps` | Helm | Keeps folders in sync between devices |
| Portainer | `portainer` | Helm | Web page for managing Kubernetes |
| Kyverno | `kyverno` | Helm | Refuses deployments that break a rule |
| Cilium | `kube-system` | Helm | Shows which services talk to each other |
| Falco | `falco` | Helm | Warns about signs of a break-in |
| HomeCloud Operator | `homecloud` | Helm | Service entries, key reminders, maintenance windows, volume limits, and the VPN lockdown |
| Flux | `flux-system` | `flux/` | Deploys the Helm charts from `main`, and updates their images |
| Argo Workflows | `argo` | Helm | Hourly CronWorkflows that run the swell and wind scrapers |
| Patching | `argo` | Helm, Ansible | Updates the Pis every month, one at a time |

## Directory Structure

```
cluster/
├── boot/                       # Flash the OS and set hostnames / SSH keys per Pi
│   ├── boot_pi.sh
│   ├── init_host.sh
│   └── README.md
├── ansible/                    # Provisioning
│   ├── ansible.cfg
│   ├── hosts                   # Inventory: master, worker1-3, postgres
│   ├── playbooks/              # site.yaml plus one playbook per component
│   ├── roles/                  # common, fixed_ip, docker, k3s_master/worker, helm, coredns,
│   │                           # node_exporter, postgres, postgres_exporter, s3_storage,
│   │                           # ssh_security, fluent_bit, handrail
│   ├── vars/                   # secrets.yaml (vault-encrypted) + example
│   └── README.md
├── helm/                       # Kubernetes deployments
│   ├── STANDARDS.md            # Chart conventions
│   ├── argo-workflows/         # Workflow engine + hourly CronWorkflows
│   ├── grafana/                # Dashboards
│   ├── garage/                 # Object storage
│   ├── loki/                   # Searchable logs
│   ├── fluent-bit/             # Sends every service's logs to Loki
│   ├── uptime-kuma/            # Checks that every service is up
│   ├── ntfy/                   # Alerts on your phone
│   ├── glance/                 # Home page with the health of everything
│   ├── handrail/               # Explains alerts on your phone
│   ├── gluetun/                # ProtonVPN gateway for what visits websites
│   ├── homecloud-operator/     # The cluster's own kinds, such as HomeService
│   ├── vm-services/            # The one list of services on the VM
│   ├── networking/             # Tailscale, names, and HTTPS
│   ├── vaultwarden/            # Password manager
│   ├── cluster-secrets/        # Which Vaultwarden items become Kubernetes secrets
│   ├── pihole/                 # Ad blocking DNS
│   ├── prometheus/             # Metrics
│   ├── filebrowser/            # Uploads and downloads files from a web page
│   ├── syncthing/              # Keeps folders in sync between devices
│   ├── portainer/              # Web page for managing Kubernetes
│   ├── patching/               # Updates the Pis every month
│   └── README.md
├── flux/                       # Deploys the charts from main, and updates images
├── postgres/                   # SQL for the PostgreSQL databases
│   ├── databases/              # surf_analytics (ingested data), handrail
│   ├── roles/                  # argo_read, argo_write, handrail_write
│   └── users/                  # platform_admin, argo_runner, handrail
├── handrail/                   # Ruby app that explains alerts, with buttons to repair them
├── operator/                   # Go code of homecloud-operator
├── tools/                      # Image with the tools for the backups and the patching
└── web-scraping/               # Scraper image run by Argo
    ├── jobs/                   # swell_scraper_hourly.py, wind_scraper_hourly.py, tests
    ├── web-scraper.Dockerfile
    └── README.md
```

## Data Flow

```
 Argo CronWorkflow (hourly)
   └─► web-scraper image
         ├─► NOAA buoys / OpenWeather ──► surf_analytics (postgres node)
         └─► run logs ──────────────────► Garage bucket argo-logs (master) ──► Loki ──► Grafana

 node_exporter (:9100, all nodes) ─┐
 postgres_exporter (:9187)        ─┼─► Prometheus ──► Grafana
 kubelet cAdvisor (:10250)        ─┤
 kube-state-metrics, services     ─┤
 Uptime Kuma (checks every minute)─┘

 Logs of every pod, k3s, SSH, PostgreSQL ──► Fluent Bit ──► Loki ──► Garage bucket loki

 Prometheus ──► Alertmanager ──► ntfy ──► your phone ──► Handrail
 Prometheus, Loki, Pi-hole ──► Glance (home page)
```

## Getting Started

### 1. Install local tooling (macOS)

```bash
brew install ansible iproute2mac helm kubectl
```

### 2. Flash and boot each Pi

Follow [boot/README.md](boot/README.md): flash Raspberry Pi OS, run `boot_pi.sh <hostname>` on the SD card, then `init_host.sh <hostname>` once the Pi is online to set up key-only SSH. Repeat for `master`, `worker1`, `worker2`, `worker3`, and `postgres`.

### 3. Provision with Ansible

Create the vault secrets and run the site playbook. See [ansible/README.md](ansible/README.md) for details and verification steps.

```bash
cd ansible
cp vars/secrets.yaml.example vars/secrets.yaml   # fill in passwords
ansible-vault encrypt vars/secrets.yaml           # password in ~/.vault_password_file
ansible-playbook playbooks/site.yaml
```

This gives each Pi a permanent address, so routers and power cuts do not matter, and installs Docker, k3s, Helm, CoreDNS host entries, Node Exporter, the SSD mount for Garage and the apps, PostgreSQL, and the PostgreSQL Exporter. The kubeconfig is fetched to `~/.kube/k3sconfig`:

```bash
export KUBECONFIG=~/.kube/k3sconfig
kubectl get nodes
```

### 4. Deploy the Helm charts

See [helm/README.md](helm/README.md) for the full walkthrough. In short:

```bash
kubectl apply -k helm/argo-workflows/.crds/
kubectl apply -f flux/releases/namespaces.yaml
kubectl create namespace external-secrets
helm upgrade --install homecloud-operator ./helm/homecloud-operator -n homecloud --wait
helm upgrade --install prometheus ./helm/prometheus -n monitoring --create-namespace
helm upgrade --install grafana ./helm/grafana -n monitoring
helm upgrade --install argo-workflows ./helm/argo-workflows -n argo --create-namespace
helm upgrade --install garage ./helm/garage -n storage --create-namespace
helm upgrade --install loki ./helm/loki -n monitoring
helm upgrade --install fluent-bit ./helm/fluent-bit -n monitoring
# Then set up the VPN gateway: helm/gluetun/README.md
# Then Tailscale and the service names: helm/networking/README.md
# Then the password manager: helm/vaultwarden/README.md
# Then ad blocking: helm/pihole/README.md
# Then the apps: helm/filebrowser/README.md and helm/syncthing/README.md
# Then the home page and uptime checks: helm/uptime-kuma/README.md and helm/glance/README.md
# Then Portainer: helm/portainer/README.md
# Then Handrail, which explains the alerts on your phone: handrail/README.md
# Last, Flux, which deploys every change after this: flux/README.md
```

### 5. Scraper image

The scraper image is built and pushed by GitHub Actions when `cluster/web-scraping/` changes on `main`. See [web-scraping/README.md](web-scraping/README.md) for local testing.

## Accessing Services

| Service | URL |
|---------|-----|
| Glance | https://glance.homecloud.internal. Start here |
| Handrail | https://handrail.homecloud.internal. When something is wrong (login in Vaultwarden) |
| Uptime Kuma | https://uptime-kuma.homecloud.internal |
| ntfy | https://ntfy.homecloud.internal |
| Vaultwarden | https://vaultwarden.homecloud.internal |
| Grafana | https://grafana.homecloud.internal (login in Vaultwarden) |
| Garage S3 API | https://garage.homecloud.internal |
| Prometheus | https://prometheus.homecloud.internal |
| Pi-hole | https://pihole.homecloud.internal/admin (login in Vaultwarden) |
| FileBrowser | https://filebrowser.homecloud.internal |
| Syncthing | https://syncthing.homecloud.internal |
| Portainer | https://portainer.homecloud.internal |
| The Pis | `ssh master`, or `ssh pi@master.local` at home without Tailscale |

These work at home and away while [Tailscale](helm/networking/README.md) is on.
