# QA Environment

A small copy of the whole HomeCloud in Docker, on one computer: the Pis, the cluster, the database, the VM, the tailnet, the VPN and the monitoring. Try a change here before it reaches the real one, or break something on purpose and see what happens.

It uses the **real playbooks, charts, scripts and alert rules** of this repository. Only what they run on, and what is outside the house, is replaced. It is never deployed anywhere.

## How It Fits Together

```mermaid
flowchart LR
  subgraph away["Network of the VM · 192.168.77.0/24"]
    laptop["<b>laptop</b><br>a device of the owner"]
    subgraph vm["<b>vm</b> · Debian, systemd, Docker"]
      heartbeat["heartbeat :9095"]
      vmx["Node Exporter, cAdvisor,<br>Fluent Bit, Handrail's SSH"]
      gluetun2["Gluetun"] --- dl["downloads<br>(stand-ins)"]
      media[("media disk<br>ext4 image")]
    end
  end

  subgraph internet["<b>internet</b> · one container"]
    headscale["Headscale + relay<br><i>for Tailscale</i>"]
    wg["WireGuard server<br><i>for ProtonVPN</i>"]
    sites["ntfy.sh, ipinfo.io, AWS S3<br><i>answered here</i>"]
  end

  subgraph home["Network of the house · 10.77.0.0/24"]
    subgraph k3s["<b>master</b> and <b>worker1</b> · real k3s"]
      ts["Tailscale pod"]
      prom["Prometheus"] --> am["Alertmanager"] --> ntfy["ntfy"]
      loki["Loki"] --> garage["Garage"]
      gluetun1["Gluetun"]
      ssd[("SSD<br>ext4 image")]
      garage --- ssd
    end
    postgres["<b>postgres</b><br>PostgreSQL, exporters"]
  end

  laptop <== tailnet ==> ts
  ts <== tailnet ==> vm
  headscale -. "who may reach what" .- ts
  headscale -.- vm
  prom -- "metrics" --> postgres
  prom -- "metrics, through the tailnet" --> vmx
  am -- "sign of life, every 5 minutes" --> heartbeat
  vmx -- "logs" --> loki
  heartbeat -- "the cluster is silent" --> sites
  gluetun1 == VPN ==> wg
  gluetun2 == VPN ==> wg
  wg --> sites
```

The two networks are separate in Docker, as they are at home and away. The only way from one to the other is the tailnet.

## Using It

You need Docker with 4 GB of memory, and 15 GB of free disk. Everything else runs in containers. On a Mac with 8 GB, close the big apps first: when the memory is full, k3s gets too slow and restarts.

It has **one worker instead of three**, because each one needs about 300 MB for itself. Services can still move, since the master runs them too. `QA_WORKERS=3 bin/qa setup` makes all three. The data of Prometheus and Loki stays on one worker, as on the real cluster. While that one is off, nothing measures and no alert fires, except the one that the VM sends by itself.

```bash
cd qa
bin/qa build                  # Once, and after a new version of k3s or an exporter
bin/qa setup                  # Everything, in the right order. "setup 5" goes on at step 5
bin/qa check                  # Is everything connected as it should be?
bin/qa compare                # What differs from the real cluster? Only reads from it
bin/qa down                   # Stops everything, and forgets it. Downloaded images are kept
```

`bin/qa` without anything lists the other commands.

### Trying a Change

Change the file in this repository, then run the part it belongs to. It uses your working copy, so there is nothing to commit first.

| What you changed | Run |
|---|---|
| A chart, or an alert rule | `bin/qa install prometheus` |
| A playbook or role for the Pis | `bin/qa play deploy_node_exporter` |
| Something for the VM | `bin/qa vm heartbeat`, with the tag of the role |
| The operator, or the tools image | `bin/qa images`, then `bin/qa install homecloud-operator` |
| Handrail | `bin/qa handrail`. With the name of a branch, or the folder of another checkout, it takes the app from there |
| The access policy of the tailnet | `docker compose restart internet`, then `bin/qa check` |

### Testing Handrail by Hand

On the test page you break something for real. In another window, you repair it in Handrail.

![The test page: scenarios on the left, what the chosen one does in the middle, and what happens now on the right](HandrailTestPage.png)

**Once**, and it takes about 15 minutes:

```bash
cd qa
bin/qa build
bin/qa setup
bin/qa handrail        # Again after each change of the app
```

**Each time:**

```bash
bin/qa lab             # http://localhost:3500. Ctrl+C ends the page
```

1. Press **Make them fast**, unless the page says that alerts fire after about a minute. Otherwise some take up to a day
2. Choose a scenario, and read **What to look for in Handrail**
3. Press **Break it**. **How far it is** follows it from the machine to Prometheus and into Handrail, in one to three minutes
4. Press **Open Handrail**, which is at `http://127.0.0.1:3400`. The password is `only-for-the-simulation`
5. Open the incident and compare it with what the page says:
   - The checks end, and the likely cause is the thing that you broke
   - The service map shows the same
   - Only the expected button is there, and it names the right machine or service
6. Press the button. Its steps and its output appear, and the feed on the test page shows what really changed
7. Wait until the alert is over, and look for it under **Resolved**. Where no button can help, the page has one for what a person would do by hand
8. Press **Put everything back** before the next scenario, also when something did not work. The page remembers what is broken, even after you close it

**To test a release**, do at least one scenario of each group on the left, one without a repair button (**postgres loses its power**), and **Handrail loses its database**.

| Good to know | |
|---|---|
| "Made-up reading" | Nothing breaks. The scenario writes a measurement that a container cannot take, such as a temperature |
| Grey scenarios | They need a second worker. Set QA up with `QA_WORKERS=3` and enough memory |
| A leak that you did not cause | With a full memory, pods can start before their network policy. Break one thing at a time, and wait for the next test |
| Alerts without a scenario | They are listed on the left, at the end, with the reason |
| Who can open it | Only this computer. The page works on the containers of QA and on nothing else |

Four faults can also be caused [without the page](HANDRAIL-DRILLS.md), and end by themselves if you forget them.

### Breaking Something

| What happens | Run | Undo |
|---|---|---|
| A Pi or the VM loses its power | `bin/qa off worker1` | `bin/qa on worker1` |
| A drive is pulled out | `bin/qa disk master out` | `bin/qa disk master in`, then restart the machine |
| A drive has damaged spots | `bin/qa disk postgres broken` | The same |
| ProtonVPN is down | `bin/qa internet vpn off` | `bin/qa internet vpn on` |
| AWS refuses the key of the backups | `bin/qa internet aws off` | `bin/qa internet aws on` |
| The whole house is offline | `bin/qa internet home off` | `bin/qa internet home on` |
| Alerts fire after a minute, instead of up to a day | `bin/qa impatient` | `bin/qa impatient off` |
| The night: backups, restore test, scan of the disks | `bin/qa nightly` | |
| What did ntfy.sh and AWS receive? | `bin/qa internet show` | |

### What Else It Is Good For

- **Upgrades**: raise the version of k3s, Tailscale or a chart, and see whether everything comes back
- **Power cuts and new routers**: turn everything off at once, and check that it starts by itself
- **Monthly patching**: the real workflow drains, updates and restarts one machine after the other
- **Alerts**: a new rule and its message, before it wakes anybody up
- **Backups**: a refused key, a full disk, and the monthly restore test
- **Who can reach what**: a change of the tailnet policy, or of the VPN lockdown
- **A new cluster from nothing**: `setup` does what the READMEs say, so it fails when they are out of date

## What Stands In for What, and Why

The rule: run the real program wherever it can run, and replace only the thing at the other end of the wire. The settings, the protocol and the ways to fail are then the real ones.

| Real | Here | Why this is a good alternative | What it cannot show |
|---|---|---|---|
| A Raspberry Pi | A container that starts Debian with **systemd**, with its own SSH, address and boot ID | The playbooks, services, timers and `homecloud-handrail.sh` see an ordinary Debian. A full virtual machine for each would need several times the memory | Its own kernel: all share the one of Docker, so when a drive of one machine fails, the kernel logs of all of them show it, and `DiskErrorLogged` fires for each. No temperature, voltage or SMART values |
| The power plug | `power`, the first program in each container. It ends the machine at once and takes its network down | Nothing is shut down cleanly, as in a real power cut. A restart gives a new boot ID, so logs and uptime behave | Damage to the card from a power cut |
| k3s | The **same version of k3s**, installed by the real role | Scheduling, storage, Traefik, DNS and network policies are the real thing | Speed. Its deadlines are longer here, since one computer does the work of six |
| The SSD, the database's drive, and `media.vhdx` | An **ext4 file system in a file**, behind a layer of Linux (device mapper) that can answer with errors | Mounts, fstab, free space and "read-only after an error" are real. Pulling it out gives the kernel errors of a real drive. The VHDX is also an ext4 image that something else attaches first | USB, SMART, and the format of the VHDX file itself |
| WSL on Windows | The **Linux inside it**: Debian with systemd and Docker, set up by the real VM playbook | Everything this repository manages is on the Linux side. An Ubuntu image with Windows around it is many GB, and does not run in Docker | The PowerShell scripts, and WSL's own network. The VM's Linux is Ubuntu at home, and Debian here |
| Tailscale's servers | **Headscale**, an open source replacement, with its own relay. The clients are the real Tailscale | The same encrypted connections, addresses and routes. It reads the **real policy** from [`tailscale/`](../tailscale/README.md), so what is blocked at home is blocked here | Sharing a device with somebody else, and the policy's own tests. `bin/qa check` tries those connections instead |
| ProtonVPN | A **WireGuard server**. Gluetun is the real one, in the cluster and on the VM | ProtonVPN uses WireGuard too, so the tunnel, the kill switch and the health check are real. Sites see another address than that of the house, so a leak is visible | Choosing a server, and an expired key at Proton |
| Docker on the Pis | A small script that runs the same image in the engine of k3s | A Pi uses Docker only to upload its backups. A second engine needs memory that is not there | Anything else that Docker can do |
| ntfy.sh, ipinfo.io, AWS S3 | A small web server with their names and certificates | It keeps what it is sent, so a test can read the message or the backup. Your phone and your AWS account are never involved | Prices, storage classes and permissions of AWS |
| Vaultwarden's login for the cluster | The real Vaultwarden and External Secrets. Between them, a small server gives the answers of `bw serve` | Secrets reach the cluster on the real path, with made-up values. The real tool needs an account that a person makes by hand | An expired session of the Bitwarden tool |
| Emby, Immich, Sonarr and the rest | A container with the same name and port that answers "ok". Those with a backup send a small one | The proxy, uptime checks, container metrics, logs and restart buttons need something with that name, and not the app itself. The database for the restore test is a real one | Anything about the apps |

### What Is Left Out

- **Dashboards and apps in the cluster** that nothing else depends on: Glance, Grafana, Portainer, Pi-hole, FileBrowser and Syncthing
- **Cilium, Falco and Kyverno**, because there is not enough memory for them. Cilium only watches traffic on the real cluster, and k3s does the blocking, so the VPN lockdown is the same here
- **The scrapers** of the surf data, whose image is private
- **The VM's nightly update** from GitHub (`homecloud-update`), so Handrail's button for it says that it does not exist
- **Flux**: `bin/qa install` installs the charts itself, in the versions from Flux's own file, so that you can try something before it is on `main`
- **Handrail** is not part of `setup`. `bin/qa handrail` adds it. To test every alert automatically, it has [its own simulation](../cluster/handrail/sim/README.md), with one small stack for each

## Safety

- **No real passwords.** The containers get a copy of the files that git knows or would add. Files that it ignores, such as `.env` or the state of Terraform, never get in, and neither do the encrypted passwords. All keys are made at the first start
- **It cannot reach the real Pis.** `10.77.0.x` is a network inside Docker here
- **It cannot touch the disks of this computer.** The machines run with full privileges, which k3s needs, so the disks of Docker are removed from each one before it starts
- **It cannot fill the disk.** `bin/qa` refuses to start when there is not enough room
- **It does use the internet**, for images and packages
- **`compare` reads from the real cluster**: Prometheus, and the names and images of what runs. It never reads secrets, and never changes anything

## Files

| | |
|---|---|
| `bin/qa` | All commands |
| `compose.yaml` | The machines, the networks and the disks |
| `machine/` | The image of the machines, their plug and drive (`power`), and what a person would set up by hand (`prepare`) |
| `control/` | The computer that runs Ansible, kubectl and helm. `values/` has what differs from the real charts |
| `internet/` | Everything outside the house |
| `vm/` | The settings of the VM that differ, and the stand-ins for its apps |
| `lab/` | The test page: `scenarios.py` has all it can break, `lab.py` runs them, and `window.py` watches the cluster and passes your browser on to Handrail |
| `bin/handrail-drill` | Causes [one of four faults](HANDRAIL-DRILLS.md) without the test page |
| `check.py`, `compare.py` | The tests, and the comparison with the real cluster |
