# Media Stack - Emby, Arr Suite and Books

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
    FlareSolverr ─┼──► Gluetun ──► ProtonVPN ──► internet
    qBittorrent ──┘

    Books:      Readarr ──► qBittorrent ──► Readarr ──► Calibre ──► media drive: books
                                                                          │
                                                        Calibre-Web ◄─────┘
    Subtitles:  Sonarr, Radarr ──► Bazarr ──► .srt files beside each video
```

## Services

| Service | Port | Purpose |
|---------|------|---------|
| Emby | 8096 | Media server |
| Ombi | 5000 | Request manager |
| Sonarr | 8989 | TV show library manager |
| Radarr | 7878 | Movie library manager |
| Readarr | 8787 | Book library manager |
| Calibre-Web | 8083 | Read and download the books. Its name is `calibre.homecloud.internal` |
| Calibre | | Adds Readarr's books to the library. Only Readarr can reach it |
| Bazarr | 6767 | Subtitles for Sonarr and Radarr |
| Prowlarr | 9696 | Indexer/source manager, through the VPN |
| FlareSolverr | | Opens indexers that check for a browser, through the VPN. Only Prowlarr can reach it |
| qBittorrent | 8080 | Download client, through the VPN |
| Gluetun | | Holds the ProtonVPN connection |

### What Goes Through the VPN

- **Prowlarr, FlareSolverr and qBittorrent** have no network of their own, only Gluetun's. Its firewall lets nothing out except through ProtonVPN, so if the VPN drops, they are offline.
- **Sonarr, Radarr and Readarr search through Prowlarr**, so their searches use the VPN too. Add indexers in Prowlarr only: one added in the others would skip the VPN. Their posters and episode lists come over the normal connection.
- **Emby, Ombi, Bazarr and Calibre-Web** use the normal connection.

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

### Step 9: FlareSolverr - Indexers behind Cloudflare

Some indexers show a "checking your browser" page, and Prowlarr fails on them. FlareSolverr opens those in a real browser.

1. In Prowlarr, **Settings** → **Indexers** → **+** → **FlareSolverr**:
   - Tags: `flaresolverr`
   - Host: `http://localhost:8191`, since both share Gluetun's network
   - Click **Test** → **Save**
2. Give the tag `flaresolverr` to each indexer that needs it. Leave the others without, as it is slow

### Step 10: Bazarr - Subtitles

1. Open http://localhost:6767
2. **Settings** → **Languages**: add your languages to the filter, make a profile with them, and choose it as the default for series and movies
3. **Settings** → **Sonarr**: turn it on, with host `sonarr`, port `8989` and its API key. The same in **Radarr**, with `radarr` and `7878`. Leave the path mappings empty: the paths are the same
4. **Settings** → **Providers**: add the websites to search. [OpenSubtitles.com](https://www.opensubtitles.com) has the most, and needs a free account, which limits how many it downloads a day. This one's login is `opensubtitles-login` in Vaultwarden. Nothing copies it here, so after changing it there, change it in Bazarr too
5. **Settings** → **General** → **Security**: set a login

### Step 11: Calibre-Web - The Book Library

The library in `/mnt/media/books` is an ordinary Calibre one, with a `metadata.db`.

1. Open http://localhost:8083 and log in as `admin` with `admin123`
2. Enter `/books` as the location of the database
3. Change the password, under **admin** at the top

### Step 12: Readarr - Book Library Manager

Readarr was retired in 2025. This is [Bookshelf](https://github.com/pennydreadful/bookshelf), the same program kept working by others.

1. Open http://localhost:8787 and set a login
2. **Settings** → **Media Management** → **Add Root Folder**:
   - Path: `/books`
   - Use Calibre: ✓, host `calibre`, port `8080`, library `books`, and no login
3. **Settings** → **Download Clients** → **+** → **qBittorrent**: as for Sonarr, with the category `readarr`
4. In Prowlarr, **Settings** → **Apps** → **+** → **Readarr**: Prowlarr Server `http://prowlarr:9696`, Readarr Server `http://readarr:8787`, and Readarr's API key

**Always add books through Readarr or Calibre-Web, never by copying files into `/mnt/media/books`.** Only what is in `metadata.db` shows up.

### Step 13: Add What Is Already on the Drive

In Sonarr and Radarr, **Library Import** adds the folders that are there. Set **Monitor** to `None` to only list them, so nothing is downloaded or replaced. This library was added that way on 2026-12-29.

To let Sonarr fetch new episodes of a series, open it and turn on the bookmark beside its name, and beside each season you want.

### Step 14: Test the System

1. In Ombi, search for content in your library
2. Click **Request** to add to your collection
3. Check Radarr/Sonarr for the new entry
4. Monitor the download progress in qBittorrent (http://localhost:8080)
5. Once complete, content appears in Emby for streaming

## Storage

- **Movies**: `/mnt/media/movies`
- **TV Shows**: `/mnt/media/tv`
- **Books**: `/mnt/media/books`, a Calibre library
- **Downloads**: `/mnt/media/downloads`
- **Settings**: `/srv/homecloud/movies`, on the VM's own disk

From Windows, the media is at `\\wsl.localhost\homecloud-vm\mnt\media`. See [The Media Drive](../README.md#the-media-drive).

## Troubleshooting

```bash
docker logs gluetun          # in the VM
```

- **Prowlarr and qBittorrent do not open**: Gluetun is not running. Run `docker compose up -d` in `/opt/homecloud/stacks/movies`
- **They open but reach nothing**: the VPN is down, or its key expired
- **Readarr finds no books**: it looks them up at [hardcover.bookinfo.pro](https://github.com/blampe/rreading-glasses), a free service run by volunteers. Its search [has not answered since 2026-11-26](https://github.com/blampe/rreading-glasses/issues/617). Until it does, search for `isbn:` and the number on the back of the book, such as `isbn:9780141439976`. Not every ISBN is known
- **Readarr has no indexers**: Prowlarr only passes on the ones that return books. Add one that does, in Prowlarr
- **Bazarr is empty**: it only knows what is in Sonarr and Radarr. [Add what is already on the drive](#step-13-add-what-is-already-on-the-drive) there
- **Sonarr shows no files for a series**: its files are numbered differently from [TheTVDB](https://thetvdb.com), which Sonarr follows. Tom and Jerry is one: TheTVDB uses the year as the season
- **Do not upgrade Calibre past 9.15** until [this bug](https://github.com/pennydreadful/bookshelf/issues/198) is fixed. The version is pinned in `docker-compose.yml`
