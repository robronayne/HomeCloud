# VM Services

Services that run as Docker containers on the Windows VM. `scripts/start_servers.ps1` launches Docker Desktop and starts both stacks on boot.

## Structure

```
vm/
├── photos/                   # Photos and videos
│   ├── terraform/            # AWS S3 cold storage infrastructure
│   ├── docker/               # Immich server, database, cache, backup sidecars
│   └── README.md             # Setup guide
│
├── movies/                   # Movies and TV
│   ├── docker-compose.yml    # Emby, Ombi, Sonarr, Radarr, Prowlarr, qBittorrent + Gluetun
│   ├── .env.example          # ProtonVPN credentials template
│   └── README.md             # Setup and configuration guide
│
└── scripts/
    └── start_servers.ps1     # Start Docker Desktop and all stacks
```

## Services

| Stack | Service | Port | Purpose | Storage |
|-------|---------|------|---------|---------|
| photos | Immich | 2283 | Photo and video backup with mobile auto-upload | `D:\immich` |
| photos | PostgreSQL, Redis | | Immich metadata and cache | `D:\immich` |
| photos | s3-sync, db-backup | | Daily database dump and sync to AWS | Glacier Deep Archive, two regions |
| movies | Emby | 8096 | Media server | `D:\movies`, `D:\tv` |
| movies | Ombi | 5000 | Request manager for Emby | |
| movies | Sonarr | 8989 | TV library manager | `D:\tv` |
| movies | Radarr | 7878 | Movie library manager | `D:\movies` |
| movies | Prowlarr | 9696 | Indexer manager for Sonarr and Radarr | |
| movies | qBittorrent + Gluetun | 8080 | Download client with all traffic through ProtonVPN | `D:\downloads` |

## Architecture

```
Windows VM (D: drive)
┌──────────────────────────────────────────────────────────────┐
│  Docker Compose (auto-start on boot)                         │
│                                                              │
│  photos/                         movies/                     │
│  ┌──────────┐ ┌──────────┐       ┌──────┐  ┌──────┐          │
│  │ Immich   │ │ Postgres │       │ Emby │  │ Ombi │          │
│  │  :2283   │ │ Redis    │       │ :8096│  │ :5000│          │
│  └────┬─────┘ └──────────┘       └──┬───┘  └──┬───┘          │
│       │                             │         │              │
│  D:\immich                          │    ┌────▼────────────┐ │
│       │                             │    │ Sonarr · Radarr │ │
│       │ daily backup                │    │ Prowlarr        │ │
│       │                             │    └────┬────────────┘ │
│       │                             │         │              │
│       │                             │    ┌────▼────────────┐ │
│       │                             │    │ qBittorrent     │ │
│       │                             │    │ via Gluetun VPN │ │
│       │                             │    └────┬────────────┘ │
│       │                             │         │              │
│       │                      D:\movies  D:\tv  D:\downloads  │
└───────┼──────────────────────────────────────────────────────┘
        ▼
 ┌─────────────┐   ┌─────────────┐
 │ AWS Glacier │   │ AWS Glacier │
 │ Deep Archive│   │ Deep Archive│
 │ us-west-1   │   │ us-west-2   │
 └─────────────┘   └─────────────┘
```

**Key points:**
- The D: drive is primary storage for everything (instant access)
- Photos and the Immich database are backed up daily to Glacier Deep Archive in two regions, about $0.20/month per 100GB
- Movies and TV stay on the D: drive only (replaceable content)
- qBittorrent runs inside Gluetun's network namespace, so downloads only flow through the VPN

## Setup

- Photos: [photos/README.md](photos/README.md)
- Movies: [movies/README.md](movies/README.md)
- Auto-start: `scripts/start_servers.ps1` expects the repository at `C:\Users\Rob\Desktop\HomeCloud`; adjust the paths if it lives elsewhere
