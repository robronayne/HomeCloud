# HomeCloud

![HomeCloud Logo](HomeCloud.png)

**Self-hosted home cloud.** Photo backup and a media stack in a WSL VM on a Windows PC, and a Raspberry Pi Kubernetes cluster for object storage, monitoring, and scheduled data jobs.

> **Legal notice**
> This project provides infrastructure for managing a personal media library. It is intended for legally obtained content only: personal media, home videos, purchased content, and content from legitimate sources. Users are responsible for complying with applicable laws and terms of service.

---

## Repository Structure

The repository is split by where things run.

```
HomeCloud/
├── vm/                       # Services in a WSL VM on the Windows PC (Docker Compose)
│   ├── wsl/                  # bootstrap.ps1: builds the VM and runs Ansible in it
│   ├── ansible/              # Docker, Tailscale, the stacks, names, and backups
│   ├── photos/               # Immich, plus Terraform for AWS cold storage
│   ├── movies/               # Emby, Ombi, the Arr suite, Calibre-Web, qBittorrent + VPN
│   ├── actual/               # Actual Budget
│   ├── papra/                # Papra, for important documents
│   ├── scripts/              # Start and stop the VM
│   └── README.md
│
├── cluster/                  # Raspberry Pi k3s cluster
│   ├── boot/                 # Flash and first-boot scripts for each Pi
│   ├── ansible/              # Docker, k3s, Helm, PostgreSQL, exporters
│   ├── helm/                 # Charts: garage, gluetun, networking, vaultwarden, cluster-secrets, pihole, prometheus, loki, grafana, argo-workflows,
│   │                         #   filebrowser, syncthing, fluent-bit, uptime-kuma, ntfy, glance, handrail, portainer, patching
│   ├── flux/                 # Deploys the charts from main, and updates images
│   ├── postgres/             # Databases, tables, roles, and users
│   ├── handrail/             # Ruby app that explains alerts, with buttons to repair them
│   ├── operator/             # Go code of the cluster's own operator
│   ├── tools/                # Image with the tools for the backups and the patching
│   ├── web-scraping/         # Python swell/wind scraper jobs run by Argo
│   └── README.md
│
├── backups/                  # Ansible role that backs up the Pis and the VM, and tests the backups
├── qa/                       # A small copy of all of this in Docker, to try changes in
├── tailscale/                # Who can reach what on the tailnet, in Terraform
├── .github/workflows/        # Lint checks and image builds
├── HomeCloud.png
└── README.md
```

## Architecture

```
              Tailscale private network, home and away
         (cluster and WSL VM: *.homecloud.internal names)
                                 │
               ┌─────────────────┴─────────────────┐
               ▼                                   ▼
┌──────────────────────────────┐    ┌──────────────────────────────────────────────────────────────┐
│ WSL VM (Docker Compose)      │    │ Raspberry Pi cluster (k3s)                                   │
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
│  prowlarr, qbittorrent → VPN │    │  └─────────────────────────────────────────┘                 │
│  gitea :3000 · caddy :80      │    │                                                              │
│                              │    │  Every node runs node_exporter; Prometheus scrapes them all. │
└──────────────────────────────┘    └──────────────────────────────────────────────────────────────┘
```

## Hardware

### Windows PC

| Part | Spec |
|------|------|
| Model | Beelink (AZW) EQ mini PC |
| CPU | AMD Ryzen 5 PRO 5650U, 6 cores and 12 threads |
| Graphics | AMD Radeon, built into the CPU |
| Memory | 16 GB DDR4 (2 × 8 GB). [4 GB is kept for graphics](vm/README.md#more-memory) |
| Storage | 512 GB NVMe SSD, and a 26 TB Seagate Expansion USB drive for media |
| OS | Windows 11 Pro |

### Raspberry Pis

All five are a Raspberry Pi 4 Model B with 4 cores at 1.8 GHz, running 64-bit Debian 13.

| Host | Memory | Storage |
|------|--------|---------|
| `master` | 8 GB | 32 GB microSD, and a 256 GB HP S750 SSD over USB |
| `worker1`–`worker3` | 8 GB each | 32 GB microSD each |
| `postgres` | 4 GB | 256 GB microSD |

## Services

### WSL VM

Runs with Docker Compose inside a WSL 2 VM that Ansible builds, and starts with the PC. Each service is also `http://<name>.homecloud.internal` on the tailnet. See [vm/README.md](vm/README.md).

| Service | Port | Purpose | Storage |
|---------|------|---------|---------|
| Immich (+ PostgreSQL, Redis) | 2283 | Photo and video backup with mobile auto-upload | `immich` on the media drive, daily backup to Glacier Deep Archive in two regions |
| Emby | 8096 | Media server, and subtitles | `movies` and `tv` on the media drive |
| Ombi | 5000 | Request manager for Emby | |
| Sonarr, Radarr | 8989, 7878 | TV and movie library managers | `tv` and `movies` on the media drive |
| Readarr, Calibre-Web | 8787, 8083 | Book library manager, and the library in the browser | `books` on the media drive |
| Prowlarr, FlareSolverr | 9696 | Indexer manager for Sonarr, Radarr and Readarr, through ProtonVPN | |
| qBittorrent via Gluetun | 8080 | Download client, all traffic through ProtonVPN | `downloads` on the media drive |
| Actual Budget | 5006 | Budget, at `https://actual.homecloud.internal` | |
| Papra | 1221 | Important documents, encrypted, at `https://papra.homecloud.internal` | |
| Gitea | 3000 | Every version of every setting on the VM | |

The cluster below also watches these: metrics and logs in Grafana, uptime in Uptime Kuma and Glance, and containers in Portainer. See [Monitoring](vm/README.md#monitoring).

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
| Handrail | any | `monitoring` | Explains alerts on your phone, with checks and buttons |
| Grafana | any | `monitoring` | Machine, Kubernetes, PostgreSQL, service, network, and log dashboards |
| Pi-hole | any | `dns` | Blocks ads for devices on the home network |
| FileBrowser | master | `apps` | Uploads and downloads files from a web page |
| Syncthing | master | `apps` | Keeps folders in sync between devices |
| Portainer | any | `portainer` | Web page for managing Kubernetes, and the containers on the VM |
| Kyverno | any | `kyverno` | Refuses deployments that break a rule |
| Cilium | all k3s nodes | `kube-system` | Shows which services talk to each other |
| Falco | all k3s nodes | `falco` | Warns about signs of a break-in |
| HomeCloud Operator | any, plus an agent on all k3s nodes | `homecloud` | Service entries, key reminders, maintenance windows, volume limits, and the VPN lockdown |
| Flux | any | `flux-system` | Deploys the Helm charts from `main`, and updates their images |
| Tailscale | any | `networking` | Access from anywhere, service names, and HTTPS |
| cert-manager | any | `cert-manager` | Creates and renews the HTTPS certificate |
| Argo Workflows | any | `argo` | Hourly CronWorkflows that run the swell and wind scrapers |
| PostgreSQL | postgres | bare metal | `surf_analytics` (ingested swell and wind data), and the history of Handrail |
| Node Exporter | all | bare metal | Host metrics for Prometheus |
| fail2ban | all | bare metal | Blocks addresses that keep failing to log in over SSH |
| PostgreSQL Exporter | postgres | bare metal | Database metrics for Prometheus |

## Backups

| What | When | Where |
|------|------|-------|
| Photos, and documents in Papra | Nightly | AWS Glacier Deep Archive, two regions |
| Passwords in Vaultwarden | Nightly | Garage, and AWS S3 in two regions, [encrypted](cluster/helm/vaultwarden/README.md#backups) |
| Settings of the VM's services | Nightly | [Gitea](vm/README.md#backups) on the same PC, and [AWS S3](backups/README.md) |
| Actual Budget, FileBrowser, Syncthing | Nightly | [AWS S3](backups/README.md) in two regions, encrypted |
| The database of Kubernetes | Nightly | The same |
| Surf data, movies, TV, books, metrics, logs, and the history of Handrail | Not backed up. They can be replaced, or missed | |

Once a month, the dump of Immich is [restored into an empty database](backups/README.md#restore-tests) to prove that it works.

If the passwords are gone, start [here](cluster/helm/vaultwarden/restore.md).

## When Something Is Wrong

Tap the alert on your phone. It opens in [Handrail](cluster/handrail/README.md), which looks for the cause and has a button for the repair. What no button can do, or what you need while the cluster is down, is written down:

| What | When |
|---|---|
| [Getting the passwords back](cluster/helm/vaultwarden/restore.md) | Vaultwarden is gone or damaged |
| [A disk that fails](cluster/ansible/roles/disk_health/README.md) | An alert about a microSD card, the SSD, or damaged files |
| [Replacing a microSD card or the SSD](cluster/boot/replace-card.md) | It is broken, or about to be |
| [Monthly patching](cluster/helm/patching/monthly-patching.md) | It stopped halfway, or you want to do it now |
| [Replacing the AWS keys](backups/aws-keys.md) | One leaked. They never expire, so there is no reminder |
| [Replacing a ProtonVPN key](cluster/helm/gluetun/vpn-keys.md) | Yearly. Scrapers and phone alerts, or downloads, stop without it |
| [Kubernetes certificates](cluster/ansible/kubernetes-certificates.md) | Yearly. `kubectl` stops working on your Mac without it |
| [Tailscale sign-ins and keys](tailscale/sign-ins-and-keys.md) | Every 180 days, for a device that expires |
| [What nothing updates](cluster/flux/manual-updates.md) | Every 3 months |
| [Restore drill](backups/restore-drill.md) | Twice a year |

You get an alert ahead of each one with a date. The dates are in the [cluster-secrets values](cluster/helm/cluster-secrets/values.yaml). A key in Vaultwarden starts its year again when you save a new one. After any other, set its next `expires` there, and push it to `main`.

## Automations

| What | When | If it fails |
|---|---|---|
| [Updates of the services](cluster/flux/README.md#image-updates) | 3 days after a release | Email from GitHub, or an alert |
| [Updates of the Pis, the VM and k3s](cluster/helm/patching/monthly-patching.md) | The first of each month | It stops at the first machine, and sends an alert |
| [Pull requests for everything else](cluster/flux/manual-updates.md) | Saturday morning, from Renovate | |
| [Backups](#backups) and restore tests | Nightly, and monthly | Alert |
| [Disk checks](cluster/ansible/roles/disk_health/README.md) | Every 15 minutes, week and month | Alert |
| [Heartbeat](vm/README.md#heartbeat) | Every 5 minutes, from the cluster to the VM | The VM tells your phone that the cluster is down |

## Networking

Cluster services have names like `https://grafana.homecloud.internal`. They work from any device with Tailscale, at home or away, and nothing is open to the internet. The Pis also have permanent addresses of their own, so power cuts and new routers need no changes. Who can reach what is in [`tailscale/`](tailscale/README.md).

See the [networking chart](cluster/helm/networking/README.md) and [Moving or Unplugging the Pis](cluster/ansible/README.md#moving-or-unplugging-the-pis). The WSL VM is its own device on the tailnet, and its services have names too, such as `http://emby.homecloud.internal`. See [Names and Remote Access](vm/README.md#names-and-remote-access).

## Trying Changes

[`qa/`](qa/README.md) is a small copy of the Pis, the cluster, the VM and the networks between them, in Docker on your Mac. It uses the same playbooks and charts as the real thing, so a change can be tried there before it is on `main`. It also has a page to [test Handrail by hand](qa/README.md#testing-handrail-by-hand).

## CI

- `check-linting.yml`: lints Helm charts and shell scripts and checks for trailing newlines on pull requests to `main`. Also tests the operator, the alerts and the playbooks, and checks that a changed image has a new version. For Handrail, it says which version a merge releases.
- `image-updates.yml`: puts new versions of the services on `main` once they are [3 days old](cluster/flux/README.md#image-updates).
- `docker-build-operator.yml`: builds the [operator](cluster/operator/README.md) image when its version is new on `main`.
- `test-handrail.yml`: runs [every test of Handrail](cluster/handrail/README.md#testing) on each pull request that changes the app, or what it works with.
- `docker-build-handrail.yml`: runs those tests on `main` after each such change. If the app changed, it then [releases](cluster/handrail/README.md#versions) the next version.
- `docker-build-tools.yml`: builds the [tools image](cluster/tools/README.md) for the backups and the patching when its version is new on `main`.
- `docker-build-scraper.yml`: builds and pushes the multi-arch scraper image when `cluster/web-scraping/` changes on `main`.
