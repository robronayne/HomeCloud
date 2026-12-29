# Media Stack - Emby + Arr Suite

Self-hosted media server with automated library management. Runs in the [WSL VM](../README.md).

> **⚠️ Legal Notice**  
> This stack is designed for managing legally obtained media content. Users must ensure compliance with all applicable copyright laws and terms of service. Legitimate use cases include:
> - Managing personal media collections (home videos, purchased content)
> - Downloading content from legal sources (public domain, Creative Commons)
> - Organizing media you own physical copies of
> - Accessing content through legitimate subscription services

## Architecture

```
┌──────────────────────────────────────────────────────────────────────┐
│                         REQUEST FLOW                                 │
└──────────────────────────────────────────────────────────────────────┘

    User Request        Ombi          Sonarr/Radarr      Prowlarr
    "Add to     ──►  (Request   ──►  (Library      ──►  (Searches
     library"         Manager)        Management)        Sources)
                                           │
                                           ▼
                                    qBittorrent
                                           │
                                           ▼
                                    media drive: movies or tv
                                           │
                                           ▼
                                    ┌─────────────┐
                                    │    Emby     │
                                    │   :8096     │
                                    └─────────────┘

    Prowlarr ─────┐
                  ├──► Gluetun ──► ProtonVPN ──► internet
    qBittorrent ──┘
```

## Services

| Service | Port | Purpose |
|---------|------|---------|
| Emby | 8096 | Media server |
| Ombi | 5000 | Request manager |
| Sonarr | 8989 | TV show library manager |
| Radarr | 7878 | Movie library manager |
| Prowlarr | 9696 | Indexer/source manager, through the VPN |
| qBittorrent | 8080 | Download client, through the VPN |
| Gluetun | | Holds the ProtonVPN connection |

### What Goes Through the VPN

- **Prowlarr and qBittorrent** have no network of their own, only Gluetun's. Its firewall lets nothing out except through ProtonVPN, so if the VPN drops, they are offline.
- **Sonarr and Radarr search through Prowlarr**, so their searches use the VPN too. Add indexers in Prowlarr only: one added in Sonarr or Radarr itself would skip the VPN. Their posters and episode lists come over the normal connection.
- **Emby and Ombi** use the normal connection.

## Setup

1. Create a WireGuard key at https://account.proton.me/u/0/vpn/WireGuard for platform **GNU/Linux**. Use a separate key from the cluster's. Note its expiry date: the VPN stops working then
2. Copy `.env.example` to `.env` and paste the `PrivateKey` value into it. Git ignores the file
3. Deploy: see [Building the VM](../README.md#building-the-vm). Ansible copies the key to the VM the first time

To check that the VPN works, run these in the VM. The two addresses must differ:

```bash
docker exec qbittorrent curl -s https://ipinfo.io/ip    # ProtonVPN's
curl -s https://ipinfo.io/ip                            # yours
```

The key is also saved as `protonvpn-wireguard-vm` in Vaultwarden, but nothing copies it from there. To replace an expired one, update that item and edit `WIREGUARD_PRIVATE_KEY` in `/opt/homecloud/stacks/movies/.env` in the VM, then run `docker compose up -d` there.

The steps below set up each service the first time.

The links work on the PC. From another device on the tailnet, use the names, such as `http://emby.homecloud.internal`.

## Configuration Guide

### Step 1: Emby - Media Server

1. Open http://localhost:8096
2. Complete the setup wizard:
   - Select language
   - Create admin account (username/password)
   - Skip library setup for now (we'll add after downloads work)
3. **Settings** → **Advanced** → **API Keys**
4. Click **+ New API Key** → Name it `Ombi` → Copy the key (save for later)

### Step 2: qBittorrent - Download Client

1. In the VM, find the temporary password: `docker logs qbittorrent | grep password`
2. Open http://localhost:8080 and log in as `admin` with it
3. Set your own under **Options** → **Web UI** → **Authentication**. Until you do, it changes at every restart
4. Under **Options** → **Advanced** → **Network interface**, choose `tun0`. qBittorrent then uses only the VPN, even in the first moment after a restart

### Step 3: Prowlarr - Configure Indexers

1. Open http://localhost:9696
2. Go to **Indexers** → **Add Indexer**
3. Configure indexers for your legal content sources
4. Examples of legitimate indexers:
   - Public domain content repositories
   - Creative Commons media libraries
   - Legal torrent distributions (Linux ISOs, open source software, etc.)
5. Click **Test All** to verify connectivity

### Step 4: Sonarr - TV Show Library Manager

1. Open http://localhost:8989
2. **Settings** → **General** → Copy **API Key** (save for later)
3. If it says "restart required", run in the VM: `docker restart sonarr`
4. **Settings** → **Download Clients** → **+ Add** → **qBittorrent**:
   - Host: `qbittorrent`
   - Port: `8080`
   - Username and password: from Step 2
   - Category: `tv-sonarr`
   - Click **Test** → **Save**
5. **Settings** → **Media Management** → **Root Folders**
6. **Add Root Folder** → Enter: `/tv` → **Save**

### Step 5: Radarr - Movie Library Manager

1. Open http://localhost:7878
2. **Settings** → **General** → Copy **API Key** (save for later)
3. If it says "restart required", run in the VM: `docker restart radarr`
4. **Settings** → **Download Clients** → **+ Add** → **qBittorrent**:
   - Host: `qbittorrent`
   - Port: `8080`
   - Username and password: from Step 2
   - Category: `movies-radarr`
   - Click **Test** → **Save**
5. **Settings** → **Media Management** → **Root Folders**
6. **Add Root Folder** → Enter: `/movies` → **Save**

### Step 6: Prowlarr - Connect to Sonarr/Radarr

**In Prowlarr (http://localhost:9696):**

1. **Settings** → **Apps** → **+ Add Application**
2. Select **Sonarr**:
   - Prowlarr Server: `http://prowlarr:9696`
   - Sonarr Server: `http://sonarr:8989`
   - API Key: (paste Sonarr's API key)
   - Click **Test** → **Save**
3. Click **+ Add Application** again
4. Select **Radarr**:
   - Prowlarr Server: `http://prowlarr:9696`
   - Radarr Server: `http://radarr:7878`
   - API Key: (paste Radarr's API key)
   - Click **Test** → **Save**

> **Note:** Use container names (`sonarr`, `radarr`, `prowlarr`), not `localhost`

### Step 7: Ombi - Request Manager

1. Open http://localhost:5000
2. Complete setup wizard (use SQLite)
3. **Settings** → **Media Server** → **Emby**:
   - Hostname: `emby`
   - Port: `8096`
   - API Key: (Emby API key from Step 1)
   - Click **Test** → **Load Libraries** → **Save**
4. **Settings** → **TV** → **Sonarr**:
   - Enable: ✓
   - Hostname: `sonarr`
   - Port: `8989`
   - API Key: (Sonarr's API key)
   - Root Path: `/tv`
   - Click **Test** → **Save**
5. **Settings** → **Movies** → **Radarr**:
   - Enable: ✓
   - Hostname: `radarr`
   - Port: `7878`
   - API Key: (Radarr's API key)
   - Root Path: `/movies`
   - Click **Test** → **Save**

### Step 8: Emby - Add Libraries

1. Open http://localhost:8096
2. **Settings** → **Library** → **Add Media Library**
3. Add **Movies**:
   - Content type: Movies
   - Folders: `/mnt/movies`
   - Save
4. Add **TV Shows**:
   - Content type: TV Shows
   - Folders: `/mnt/tv`
   - Save

### Step 9: Test the System

1. In Ombi, search for content in your library
2. Click **Request** to add to your collection
3. Check Radarr/Sonarr for the new entry
4. Monitor the download progress in qBittorrent (http://localhost:8080)
5. Once complete, content appears in Emby for streaming

## Storage

- **Movies**: `/mnt/media/movies`
- **TV Shows**: `/mnt/media/tv`
- **Downloads**: `/mnt/media/downloads`
- **Settings**: `/srv/homecloud/movies`, on the VM's own disk

From Windows, the media is at `\\wsl.localhost\homecloud-vm\mnt\media`. See [The Media Drive](../README.md#the-media-drive).

## Troubleshooting

```bash
docker logs gluetun          # in the VM
```

- **Prowlarr and qBittorrent do not open**: Gluetun is not running. Run `docker compose up -d` in `/opt/homecloud/stacks/movies`
- **They open but reach nothing**: the VPN is down, or its key expired
