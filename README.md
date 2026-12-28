# HomeCloud

![HomeCloud Logo](HomeCloud.png)

**Self-hosted home cloud.** Photo backup and a media stack on a Windows VM, and a Raspberry Pi Kubernetes cluster for object storage, monitoring, and scheduled data jobs.

> **Legal notice**
> This project provides infrastructure for managing a personal media library. It is intended for legally obtained content only: personal media, home videos, purchased content, and content from legitimate sources. Users are responsible for complying with applicable laws and terms of service.

---

## Repository Structure

The repository is split by where things run.

```
HomeCloud/
├── vm/                       # Services on the Windows VM (Docker Compose)
│   ├── photos/               # Immich, plus Terraform for AWS cold storage
│   ├── movies/               # Emby, Ombi, Sonarr, Radarr, Prowlarr, qBittorrent + VPN
│   ├── scripts/              # start_servers.ps1: launches Docker Desktop and both stacks
│   └── README.md
│
├── cluster/                  # Raspberry Pi k3s cluster
│   ├── boot/                 # Flash and first-boot scripts for each Pi
│   ├── ansible/              # Docker, k3s, Helm, PostgreSQL, exporters
│   ├── helm/                 # Charts: garage, gluetun, networking, vaultwarden, cluster-secrets, pihole, prometheus, loki, grafana, argo-workflows,
│   │                         #   filebrowser, syncthing, fluent-bit, uptime-kuma, ntfy, glance, portainer
│   ├── flux/                 # Deploys the charts from main, and updates images
│   ├── postgres/             # surf_analytics schema, roles, and users
│   ├── web-scraping/         # Python swell/wind scraper jobs run by Argo
│   └── README.md
│
├── .github/workflows/        # Lint checks and scraper image build
├── HomeCloud.png
└── README.md
```

## Architecture

```
              Tailscale private network, home and away
        (cluster: *.homecloud.internal · Windows VM: planned)
                                 │
               ┌─────────────────┴─────────────────┐
               ▼                                   ▼
┌──────────────────────────────┐    ┌──────────────────────────────────────────────────────────────┐
│ Windows VM (Docker Compose)  │    │ Raspberry Pi cluster (k3s)                                   │
│                              │    │                                                              │
│  photos/                     │    │  master               worker1     worker2     worker3        │
│  immich-server        :2283  │    │  ┌────────────────┐   ┌───────┐   ┌───────┐   ┌───────┐      │
│  immich-postgres · redis     │    │  │ k3s server     │   │ k3s   │   │ k3s   │   │ k3s   │      │
│  s3-sync · db-backup         │    │  │ Garage · apps  │   │ agent │   │ agent │   │ agent │      │
│          │ daily backup      │    │  │ node_exporter  │   └───────┘   └───────┘   └───────┘      │
│          ▼                   │    │  └────────────────┘   Prometheus, Loki, Grafana,             │
│  AWS Glacier Deep Archive    │    │                       Vaultwarden, Argo, scrapers: any node  │
│  us-west-1 · us-west-2       │    │                                                              │
│                              │    │  postgres (bare metal, outside k3s)                          │
│  movies/                     │    │  ┌─────────────────────────────────────────┐                 │
│  emby :8096 · ombi :5000     │    │  │ PostgreSQL  surf_analytics        :5432 │                 │
│  sonarr :8989 · radarr :7878 │    │  │ postgres_exporter · node_exporter       │                 │
│  prowlarr :9696              │    │  └─────────────────────────────────────────┘                 │
│  qbittorrent :8080 → gluetun │    │                                                              │
│  (ProtonVPN)                 │    │  Every node runs node_exporter; Prometheus scrapes them all. │
└──────────────────────────────┘    └──────────────────────────────────────────────────────────────┘
```

## Services

### Windows VM

Runs with Docker Compose and auto-starts on boot. See [vm/README.md](vm/README.md).

| Service | Port | Purpose | Storage |
|---------|------|---------|---------|
| Immich (+ PostgreSQL, Redis) | 2283 | Photo and video backup with mobile auto-upload | `D:\immich`, daily backup to Glacier Deep Archive in two regions |
| Emby | 8096 | Media server | `D:\movies`, `D:\tv` |
| Ombi | 5000 | Request manager for Emby | |
| Sonarr, Radarr | 8989, 7878 | TV and movie library managers | `D:\tv`, `D:\movies` |
| Prowlarr | 9696 | Indexer manager for Sonarr and Radarr | |
| qBittorrent via Gluetun | 8080 | Download client, all traffic through ProtonVPN | `D:\downloads` |

### Raspberry Pi Cluster

Five Pis: `master`, `worker1`–`worker3`, and `postgres`. k3s runs on the first four; PostgreSQL runs bare metal on the fifth. See [cluster/README.md](cluster/README.md).

| Service | Node | Namespace | Purpose |
|---------|------|-----------|---------|
| k3s | master (server), worker1–3 (agents) | | Kubernetes |
| Garage | master | `storage` | S3-compatible object storage on the master SSD |
| Prometheus | any | `monitoring` | Machine, Kubernetes, PostgreSQL, and service metrics. 15-day retention |
| Loki | any | `monitoring` | Searchable logs from every service, kept for 14 days |
| Fluent Bit | all | `monitoring` | Sends logs to Loki. Bare metal on `postgres` |
| Uptime Kuma | any | `monitoring` | Checks that every service is up |
| ntfy, Alertmanager | any | `monitoring` | Alerts on your phone |
| Glance | any | `monitoring` | Home page with the health of everything |
| Grafana | any | `monitoring` | Machine, Kubernetes, PostgreSQL, service, network, and log dashboards |
| Pi-hole | any | `dns` | Blocks ads for devices on the home network |
| FileBrowser | master | `apps` | Uploads and downloads files from a web page |
| Syncthing | master | `apps` | Keeps folders in sync between devices |
| Portainer | any | `portainer` | Web page for managing Kubernetes |
| Flux | any | `flux-system` | Deploys the Helm charts from `main`, and updates their images |
| Tailscale | any | `networking` | Access from anywhere, service names, and HTTPS |
| cert-manager | any | `cert-manager` | Creates and renews the HTTPS certificate |
| Argo Workflows | any | `argo` | Hourly CronWorkflows that run the swell and wind scrapers |
| PostgreSQL | postgres | bare metal | `surf_analytics` (ingested swell and wind data) |
| Node Exporter | all | bare metal | Host metrics for Prometheus |
| fail2ban | all | bare metal | Blocks addresses that keep failing to log in over SSH |
| PostgreSQL Exporter | postgres | bare metal | Database metrics for Prometheus |

## Networking

Cluster services have names like `https://grafana.homecloud.internal`. They work from any device with Tailscale, at home or away, and nothing is open to the internet. The Pis also have permanent addresses of their own, so power cuts and new routers need no changes.

See the [networking chart](cluster/helm/networking/README.md) and [Moving or Unplugging the Pis](cluster/ansible/README.md#moving-or-unplugging-the-pis). The Windows VM services do not have names yet.

## CI

- `check-linting.yml`: lints Helm charts and shell scripts and checks for trailing newlines on pull requests to `main`.
- `docker-build-scraper.yml`: builds and pushes the multi-arch scraper image when `cluster/web-scraping/` changes on `main`.
