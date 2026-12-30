# VM Services

Services that run as Docker containers inside a WSL 2 VM on the Windows PC. Windows only hosts the VM and the big drive. Everything inside the VM is set up by Ansible from this folder, so the VM can be thrown away and rebuilt.

## Structure

```
vm/
├── wsl/                        # Building the VM, from Windows
│   ├── bootstrap.ps1           # Run this one. Builds or updates everything
│   ├── setup_windows.ps1       # The steps that need administrator rights, run by bootstrap.ps1
│   ├── wslconfig               # CPU, swap and idle settings for WSL. bootstrap.ps1 adds the memory
│   ├── seed.sh                 # Creates the Linux user and installs Ansible
│   ├── run_playbook.sh         # Runs the playbook inside the VM
│   └── check_services.sh       # Is every service up?
│
├── ansible/                    # Everything inside the VM
│   ├── group_vars/all.yaml     # Every setting, with the reason for it
│   ├── playbooks/site.yaml     # The whole VM, in order
│   └── roles/                  # base, storage, docker, tailscale, stacks, gitea, proxy, monitoring
│
├── photos/                     # Photos and videos
│   ├── terraform/              # AWS S3 cold storage infrastructure
│   ├── docker/                 # Immich server, database, cache, backup sidecars
│   └── README.md               # Setup guide
│
├── movies/                     # Movies and TV
│   ├── docker-compose.yml      # Emby, Ombi, the Arr suite, Calibre-Web, qBittorrent + VPN
│   └── README.md               # Setup and configuration guide
│
├── actual/                     # Actual Budget
├── papra/                      # Papra, for important documents
│
└── scripts/
    ├── start_servers.ps1       # Start the VM, and with it every service
    ├── stop_servers.ps1        # Stop everything and let go of the media drive
    └── common.ps1              # Paths and home network ports, shared by the scripts
```

## Services

| Stack | Service | Name | Port | Purpose |
|-------|---------|------|------|---------|
| photos | Immich | `immich.homecloud.internal` | 2283 | Photo and video backup with mobile auto-upload |
| photos | PostgreSQL, Redis | | | Immich metadata and cache |
| photos | s3-sync, db-backup | | | Daily database dump and sync to Glacier Deep Archive |
| movies | Emby | `emby.homecloud.internal` | 8096 | Media server |
| movies | Ombi | `ombi.homecloud.internal` | 5000 | Request manager for Emby |
| movies | Sonarr | `sonarr.homecloud.internal` | 8989 | TV library manager |
| movies | Radarr | `radarr.homecloud.internal` | 7878 | Movie library manager |
| movies | Readarr | `readarr.homecloud.internal` | 8787 | Book library manager |
| movies | Calibre-Web | `calibre.homecloud.internal` | 8083 | Read and download the books |
| movies | Calibre | | | Adds Readarr's books to the library |
| movies | Prowlarr | `prowlarr.homecloud.internal` | 9696 | Indexer manager for Sonarr, Radarr and Readarr, through the VPN |
| movies | FlareSolverr | | | Opens indexers that check for a browser, through the VPN |
| movies | qBittorrent | `qbittorrent.homecloud.internal` | 8080 | Download client, through the VPN |
| movies | Gluetun | | | ProtonVPN connection for those three |
| actual | Actual Budget | `actual.homecloud.internal` | 5006 | Budget, over [`https`](actual/README.md#why-this-one-uses-https) |
| papra | Papra | `papra.homecloud.internal` | 1221 | Important documents, encrypted, over `https` |
| gitea | Gitea | `gitea.homecloud.internal` | 3000 | Every version of every setting on the VM |
| proxy | Caddy | `vm.homecloud.internal` | 80 | Gives each service its name |
| monitoring | cAdvisor, Portainer agent | | 8081, 9001 | Let the cluster [watch this VM](#monitoring) |

On the PC itself, every port also answers on `localhost`. Emby also answers on the [home network](#home-network).

## How It Works

```
Windows PC
┌───────────────────────────────────────────────────────────────────────┐
│  WSL 2 VM "homecloud-vm" (Ubuntu 24.04, 6 GB, 8 threads)              │
│  ┌─────────────────────────────────────────────────────────────────┐  │
│  │  Tailscale ── vm.homecloud.internal, its own device on the      │  │
│  │      │        tailnet, beside the Pi cluster                    │  │
│  │      ▼                                                          │  │
│  │  Caddy :80 ──► emby · ombi · sonarr · radarr · readarr          │  │
│  │                calibre · prowlarr · qbittorrent                 │  │
│  │                immich · actual · papra · gitea                  │  │
│  │                                                                 │  │
│  │  /srv/homecloud      settings and databases, on the VM's disk   │  │
│  │  /mnt/media ─────────────────────────────────────────┐          │  │
│  │                                                      │          │  │
│  │  Gitea, nightly ── every version of the settings     │          │  │
│  └──────────────────────────────────────────────────────┼──────────┘  │
│                                                         ▼             │
│  C: (NVMe) holds the VM's disk          D: (24 TB USB) movies, tv,    │
│                                         downloads, books, immich      │
└───────────────────────────────────────────────────────┬───────────────┘
                                                        │ Immich, daily
                                                        ▼
                                      AWS Glacier Deep Archive, two regions
```

**Key points:**
- **Windows side**: `wslconfig` sizes the VM, `bootstrap.ps1` builds it, and a scheduled task attaches the media disk and starts the VM with the PC.
- **Linux side**: Ansible installs Docker and Tailscale, mounts the media disk, deploys each stack, and commits the settings to Gitea every night. `group_vars/all.yaml` holds every setting.
- **Settings and databases** live on the VM's own disk. SQLite and PostgreSQL are slow and fragile on a Windows folder.
- **Media** lives in a Linux disk image on the D: drive. Each compose file reaches it through `/mnt/media`, so how the drive is attached can change without touching a service.
- **If the drive is unplugged, Docker does not start.** A missing drive never looks like an empty library.

### Where Things Live

| In the VM | What | Backed up by |
|---|---|---|
| `/srv/homecloud/<stack>/<service>` | Settings and databases | Gitea. Immich's database by Glacier |
| `/srv/homecloud/papra` | Documents | Glacier Deep Archive, two regions |
| `/srv/homecloud/actual` | Budgets | **Not backed up yet** |
| `/opt/homecloud/stacks/<stack>` | `docker-compose.yml` and `.env` | Gitea |
| `/etc/homecloud` | Generated passwords, root only: the `admin` of Readarr and Calibre-Web, and Gitea's. Only Gitea's is made again on a rebuild | Not backed up, save them in Vaultwarden. To see them: `sudo sh -c 'tail -n +1 /etc/homecloud/*-admin.password'` |
| `/mnt/media/immich` | Photos | Glacier Deep Archive, two regions |
| `/mnt/media/movies`, `tv`, `downloads`, `books` | Media | Not backed up, replaceable |

## Building the VM

You need Windows 11 with WSL (`wsl --install --no-distribution`), and a big drive as `D:`.

1. **Fill in the secrets**, in three files that git ignores. Copy each from the `.env.example` beside it:
   - `photos/docker/.env`: AWS keys and a database password, see [photos/README.md](photos/README.md)
   - `movies/.env`: a ProtonVPN key, see [movies/README.md](movies/README.md#setup)
   - `papra/.env`: two random keys, and the AWS keys again, see [papra/README.md](papra/README.md#setup)
2. **Build everything**, from PowerShell in the repository. Windows asks for administrator rights once:

   ```powershell
   .\vm\wsl\bootstrap.ps1
   ```

3. **Join the tailnet.** It prints a Tailscale login link. Open it and sign in.
4. **Set up the services**: [Emby and the rest](movies/README.md), [Immich](photos/README.md#step-3-start-immich), and [Actual](actual/README.md#first-start).

| Step in `bootstrap.ps1` | What it does |
|---|---|
| Size | Writes `%UserProfile%\.wslconfig` from `wslconfig`, with memory to match the PC |
| VM | Installs Ubuntu as `homecloud-vm`, with the user `homecloud` and Ansible |
| `setup_windows.ps1` | Creates the [media disk](#the-media-drive), opens the [home network](#home-network) ports, and adds the task that starts the VM with the PC |
| Ansible | Everything inside the VM |
| `start_servers.ps1` | Starts whatever is not running yet |

Run it again after any change in this folder. It only changes what differs, and asks for administrator rights only when something on the Windows side is missing.

**The startup task** runs before anyone signs in, and logs to `%LOCALAPPDATA%\HomeCloud\start.log`. To recover from a power cut without a press of the button, also set the PC's BIOS to turn on when power returns.

### Which Scripts You Run

| Script | When |
|---|---|
| `wsl/bootstrap.ps1` | To set the VM up, and after changes in this folder |
| `scripts/stop_servers.ps1`, `start_servers.ps1` | Before and after unplugging the drive. The startup task runs `start_servers.ps1` for you |
| `wsl/setup_windows.ps1` | Only after changing `$LanPorts` in `common.ps1`, or with `-Remove` to undo it |
| The others | Never by hand. The ones above use them |

### Day to Day

```powershell
wsl -d homecloud-vm                                    # a shell in the VM
.\vm\wsl\bootstrap.ps1 -AnsibleArgs '--tags','stacks'  # redeploy the compose files only
wsl -d homecloud-vm --exec bash /mnt/c/Users/Rob/Desktop/HomeCloud/vm/wsl/check_services.sh
```

Inside the VM:

```bash
cd /opt/homecloud/stacks/movies && docker compose logs -f emby
sudo homecloud-config-history         # commit the settings to Gitea now
systemctl list-timers 'homecloud-*'  # when the next commit runs
```

Edit a compose file here in the repository, then redeploy, from this PC or [another computer](#managing-the-vm-from-another-computer). The copy under `/opt/homecloud/stacks` is overwritten each time.

### Upgrading the Services

The compose files use tags such as `latest`, but nothing is upgraded behind your back. A redeploy keeps the images the VM already has. To fetch newer ones:

```powershell
.\vm\wsl\bootstrap.ps1 -AnsibleArgs '--tags','stacks','-e','stacks_pull=true'
```

Run `sudo homecloud-config-history "Before the upgrade"` in the VM first. Most of these services upgrade their database on the first start of a new version, and cannot go back.

## Size of the VM

The PC has 6 cores and 12 threads. `bootstrap.ps1` gives the VM memory to match the PC, and `wslconfig` gives it 8 threads and 4 GB of swap.

| Memory Windows reports | The VM gets | Enough for |
|---|---|---|
| 11.9 GB, now | 6 GB | Everything idle and two bursts, with nothing to spare |
| 15.4 GB, with less [reserved for graphics](#more-memory) | 9 GB | Three people at once |
| 31 GB, with two 16 GB sticks | 22 GB | Everything, with room to grow |

| | Memory | From |
|---|---|---|
| Emby, Immich, Sonarr, Radarr, Ombi, Prowlarr, PostgreSQL, Redis, sidecars | 1.7 GB | Measured on 2026-12-28, all idle |
| qBittorrent, Gluetun | 0.3 GB | Estimated |
| Readarr, Calibre, Calibre-Web, FlareSolverr, Actual, Papra | 0.7 GB | Measured on 2026-12-29, all idle |
| Gitea, Caddy, Tailscale, Docker, systemd | 0.6 GB | Estimated |
| **At rest** | **3.3 GB** | |
| Two bursts at once, of a transcode or a photo import | 1.5 GB | Estimated |
| File cache, for streaming and the databases | 0.7 GB | |
| **Total** | **5.5 GB** | |

- **Memory** is the tight one. 6 GB leaves Windows the other half, and two bursts at once only just fit. A third pushes idle services into swap. Emby and Immich are capped at 2 GB each in their compose files, so one runaway job cannot take the VM down.
- **CPU** is idle most of the time. A software transcode uses every thread it gets, so the VM has 8 and Windows keeps 4.
- **Three people streaming** is mostly about formats. A device that plays the file as it is costs almost nothing. One that needs it converted takes several threads and up to 0.5 GB, because the VM cannot use the graphics chip. Prefer apps that play HEVC, such as those on an Apple TV or a recent smart TV, and choose **Original** quality.

`.wslconfig` applies to all of WSL, and only after `wsl --shutdown`.

### More Memory

The PC has 16 GB, but Windows only sees 11.9 GB. The BIOS keeps the other 4 GB for the graphics chip.

**Leave it that way while the PC is also used for games.** Checked on 2026-12-29:

- **The VM does not need more yet.** It uses 3.1 of its 6 GB, and no container has run out of memory.
- **Windows is the tighter side**, with 2.7 GB free. Never give the VM 9 GB without the BIOS change, which would leave Windows about 3 GB.
- **Games would lose out.** Windows and the graphics chip share 9.9 GB now. After the change and a 9 GB VM, they would share about 6.4 GB.

It is worth doing if the PC stops being used for games, or if several people streaming at once is too much for the VM:

1. **In the BIOS**, find **UMA Frame Buffer Size**, often under **Advanced → AMD CBS → NBIO → GFX Configuration**, and set it to `512M`. The names differ between boards. On some, first set the option above it to **UMA_SPECIFIED**
2. **In PowerShell**, once Windows has started again:

   ```powershell
   .\vm\wsl\bootstrap.ps1        # sees the new amount
   .\vm\scripts\stop_servers.ps1
   wsl --shutdown
   .\vm\scripts\start_servers.ps1
   ```

For more, the PC takes two 16 GB sticks of DDR4-3200 SO-DIMM, the most it reports it can use. Run the same commands after fitting them.

## The Media Drive

Everything the services store on the big drive is in one Linux disk image, `D:\homecloud\media.vhdx`. The rest of D: is ordinary Windows storage, for Steam and anything else.

| In the VM | In Windows |
|---|---|
| `/mnt/media/{movies,tv,downloads,books,immich}` | `\\wsl.localhost\homecloud-vm\mnt\media` |

- **It grows** as files are added, up to 18 TB. It does not shrink by itself when files are deleted.
- **Attaching it needs administrator rights**, and WSL forgets it at every `wsl --shutdown`. The startup task attaches it, and `start_servers.ps1` asks the task to.
- **Never delete or move `media.vhdx`.** It is the whole library, photos included. Only the photos have a copy elsewhere, in Glacier.
- **Keep some of D: free.** If D: fills up before the image reaches 18 TB, the VM's disk stops working even though Linux still shows room.
- **On a new PC**, `setup_windows.ps1` attaches the image if it is already on D:, and creates an empty one if not. It never formats an image that exists.

Keep the drive in a USB 3 port. The VM reads it at about 240 MB/s there. A USB 2.0 port gives 38 MB/s, too slow for several streams at once.

It is an image, not the drive itself, because `wsl --mount` does not take USB drives. Reading Windows folders from the VM works too, but at a third of the speed.

### Unplugging the Drive

```powershell
.\vm\scripts\stop_servers.ps1     # then "Safely Remove Hardware" in the taskbar
.\vm\scripts\start_servers.ps1    # once it is back
```

## Names and Remote Access

The VM joins the same tailnet as the Pi cluster, as its own device named `vm`. The cluster's DNS answers for `homecloud.internal`, so the VM's names are defined there.

1. **Join the tailnet.** `bootstrap.ps1` prints a login link the first time. To skip it, put an auth key in `ansible/vars/secrets.yaml`.
2. **Tell the cluster's DNS.** Set `vm.address` in [cluster/helm/networking/values.yaml](../cluster/helm/networking/values.yaml) to the address the playbook prints. Flux deploys it once it is on `main`.
3. **Open** `http://emby.homecloud.internal` from any device on the tailnet.

- **Type `http://`, not `https://`.** These services have no certificate and do not need one: Tailscale encrypts the traffic. Only Actual and Papra use [`https`](actual/README.md#why-this-one-uses-https), with the cluster's certificate.
- **The tag.** The VM asks for `tag:homecloud`, the same as the cluster's Tailscale pod, so its login never expires.
- **Routes and DNS.** The VM accepts the cluster's routes and DNS, so it can reach the Pis and resolve their names too.
- **Without the cluster**, the names stop resolving. `http://vm:8096` still works through Tailscale's own naming, and so does `localhost` on the PC.

### Home Network

A TV has no Tailscale, so Emby is also at `http://<the PC's address>:8096` for devices on the same network. `ipconfig` shows the address, under Wi-Fi or Ethernet.

- **Reserve the address** for the PC in the router's settings, or the TV loses Emby when it changes.
- **Type the address in the Emby app.** It does not find the server by itself.
- **Only this network can connect.** The firewall rule refuses everything else, and nothing is open to the internet.
- **To open another service**, add its port to `$LanPorts` in `scripts/common.ps1` and run `wsl/setup_windows.ps1`.

## Managing the VM from Another Computer

Any computer signed in to the tailnet can deploy to the VM, such as your Mac. SSH uses the Tailscale login, so there are no keys to set up.

**Once**, in the [Tailscale admin console](https://login.tailscale.com/admin/acls) under **Access controls → JSON editor**, add this rule at the start of the `"ssh": [` list:

```json
{"action": "accept", "src": ["autogroup:member"], "dst": ["tag:homecloud"], "users": ["homecloud"]},
```

If there is no `"ssh"` list, add `"ssh": [ ... ],` with the rule inside, after the first `{`.

**Then**, with Ansible installed and this repository checked out:

```bash
ssh homecloud@vm                                      # a shell in the VM
cd vm/ansible
ansible-playbook playbooks/site.yaml                  # deploy everything
ansible-playbook playbooks/site.yaml --tags stacks    # only the compose files
```

It deploys that checkout, so pull first. The secrets stay on the VM, and the checkout does not need them.

| | Another computer | The PC |
|---|---|---|
| Compose files, settings, upgrades, logs, restarts of services | Yes | Yes |
| Start the VM when it is off, and attach the media disk | No | At startup, or `start_servers.ps1` |
| VM size, home network ports, the startup task | No | `bootstrap.ps1` |

**The Pis** need nothing new in Tailscale. They use their own SSH keys: `ssh pi@master.homecloud.internal`, and the same for `worker1`, `worker2`, `worker3` and `postgres`.

For the last two rows from afar, turn on Remote Desktop on the PC and connect to its Tailscale address.

## Backups

Every settings file and settings database is committed to a private repository on the VM's own Gitea at 03:10 each night, so any night can be compared with any other and brought back.

| In `homecloud/vm-config` | What |
|---|---|
| `config/` | Text settings of each service: `.xml`, `.json`, `.yml`, `.conf` |
| `stacks/` | `docker-compose.yml`, `.env` and the `Caddyfile` |
| `databases/` | The SQLite databases of Emby, Ombi, the Arr services and Calibre-Web, as SQL text. Most of their settings are in there |

- **A night without changes gets no commit.** The services note the time of every task they run, so a night where only those times changed counts as one.
- **The repository is on the same disk as what it tracks**, the PC's C: drive. It undoes a bad change or a bad upgrade. It does not survive the loss of that disk. For that, add a push mirror in Gitea, under the repository's **Settings → Mirror Settings**, to a private repository somewhere else.
- **It holds secrets**, such as API keys and the Immich `.env`, exactly as the files do. It is private. Give any mirror the same care.
- **Papra and Actual are not in it.** Papra has [its own backup](papra/README.md#backups). Nothing backs up the budgets yet.
- **Immich is not in it.** Its sidecars dump the database every day at 02:00, and send the dump and the photos to Glacier in two regions.
- **Commit by hand** before you change something: `sudo homecloud-config-history "Before upgrading Sonarr"`

The Gitea login is `homecloud`, with the password in `/etc/homecloud/gitea-admin.password`.

To get a database back, here Sonarr's from the last commit:

```bash
cd /opt/homecloud/stacks/movies && docker compose stop sonarr
sudo git -C /var/lib/homecloud/config-history log --oneline     # pick a night
sudo git -C /var/lib/homecloud/config-history show HEAD:databases/movies/sonarr/sonarr.db.sql > /tmp/sonarr.sql
sqlite3 /tmp/sonarr.db < /tmp/sonarr.sql
sudo rm -f /srv/homecloud/movies/sonarr/sonarr.db-{wal,shm}
sudo install -o 1000 -g 1000 -m 644 /tmp/sonarr.db /srv/homecloud/movies/sonarr/sonarr.db
docker compose start sonarr
```

## Monitoring

The Pi cluster watches this VM, in the same places as everything else:

| Where | What |
|---|---|
| Grafana, **VM - Health** | The VM's processor, memory and disks, each container, and what is up |
| Grafana, **Services - Logs** | The logs of every service, kept in Garage for 14 days |
| [Glance](https://glance.homecloud.internal) | Every service, with its uptime |
| [Uptime Kuma](https://uptime-kuma.homecloud.internal) | A check of each service every minute |
| [Portainer](https://portainer.homecloud.internal) | The containers, to look at and restart |

```
Fluent Bit ──► Loki, over HTTPS
Node Exporter :9100 · cAdvisor :8081 ◄── Prometheus
Portainer agent :9001 ◄── Portainer
Caddy :80 ◄── Uptime Kuma
```

- **New containers** need no setup for logs, metrics and Portainer. Add them to Glance and Uptime Kuma [by hand](#adding-a-service).
- **Logs on the VM itself** are limited to 250 MB for each container, and to 14 days and 2 GB for the system. If you change `docker_log_max_size` or `docker_log_max_files` in [`all.yaml`](./ansible/group_vars/all.yaml), deploy, then recreate the containers on the VM. This stops each service for a moment:

  ```bash
  for stack in /opt/homecloud/stacks/*/; do (cd "$stack" && docker compose up -d --force-recreate); done
  ```
- **Node Exporter and Fluent Bit** run outside Docker, so they keep working when Docker does not.
- **The cluster connects through its Tailscale pod**, which passes on only the ports in `vm.ports` in the [networking chart](../cluster/helm/networking/README.md#reaching-the-vm-from-the-cluster).

**The first time**, run it from a computer where `kubectl` reaches the cluster, such as your Mac. It copies the logins for Loki and Portainer to the VM, and from then on any computer can deploy:

```bash
cd vm/ansible && ansible-playbook playbooks/site.yaml --tags monitoring
```

Do the same after a rebuild of the VM, or when one of those logins or the cluster's certificate authority changes. Then [add the VM to Portainer](../cluster/helm/portainer/README.md#the-wsl-vm), once.

## Adding a Service

1. Add the service to a compose file, or add a new stack folder with its own
2. Keep settings under `${CONFIG_DIR:?}/<service>` and media under `${MEDIA_DIR:?}`
3. List a new stack under `stacks` in `ansible/group_vars/all.yaml`. If it needs passwords, give it an `env_file` and `env_secrets`, as `photos` has
4. Add its name and port to `proxy_services` there, and its name to `vm.services` in the cluster's networking chart. To give it `https`, use `vm.httpsServices` instead
5. Add it to [Uptime Kuma](../cluster/helm/uptime-kuma/README.md#adding-a-service) and [Glance](../cluster/helm/glance/README.md#changing-the-page)
6. Deploy it

Its settings are committed to Gitea, and its logs sent to Loki, without any setup.

## Troubleshooting

```powershell
wsl -l -v                                  # is homecloud-vm running?
wsl -d homecloud-vm -- systemctl status docker mnt-media.mount tailscaled
```

- **Nothing runs after a restart**: the drive was not there when the VM started, so Docker stayed down. Plug it in and run `.\vm\scripts\start_servers.ps1`
- **The VM stops by itself**: `.wslconfig` is not in place, or WSL has not been restarted since. Run `bootstrap.ps1`, then `wsl --shutdown`
- **Names do not resolve**: check `vm.address` in the networking chart against `tailscale ip -4` on the VM, and see the [networking README](../cluster/helm/networking/README.md#troubleshooting)
- **`address already in use` when a stack starts**: another program on the PC, such as Docker Desktop, uses the same port
- **`tailnet policy does not permit you to SSH`**: the rule in [Managing the VM from Another Computer](#managing-the-vm-from-another-computer) is missing
- **No logs in Grafana**: `journalctl -u fluent-bit -n 20` on the VM. If the login changed, see [Monitoring](#monitoring)
- **A TV cannot reach Emby**: check that it is on the same Wi-Fi, and that the PC's address has not changed. Some guest networks keep devices apart
