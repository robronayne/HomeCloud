# Running the Ansible Playbook

To set up your Raspberry Pi cluster, including installing and updating dependencies, Docker, Helm, and k3s, follow these steps:

## Configure Ansible Hosts

### Create the Ansible Hosts File

Before running the playbook, create an inventory file to define your cluster nodes. Create a file named `hosts` in the `ansible` directory:

```
[master_node]
master ansible_host=master.local node_ip=10.77.0.10

[worker_nodes]
worker1 ansible_host=worker1.local node_ip=10.77.0.11
worker2 ansible_host=worker2.local node_ip=10.77.0.12
worker3 ansible_host=worker3.local node_ip=10.77.0.13

[database_node]
postgres ansible_host=postgres.local node_ip=10.77.0.20

[rpi_cluster:children]
master_node
worker_nodes
database_node

[rpi_cluster:vars]
ansible_user=pi
ansible_ssh_private_key_file=~/.ssh/cluster_key
```

Ansible reaches the Pis by their `.local` names, which each Pi announces itself. Run it from the same network as the Pis. `node_ip` is the permanent address each Pi is given.

### Verification

Ping All Nodes:
```bash
ansible all -m ping
```

Expected Output:
```javascript
master | SUCCESS => {
   "changed": false,
   "ping": "pong"
}
worker1 | SUCCESS => {
   "changed": false,
   "ping": "pong"
}
worker2 | SUCCESS => {
   "changed": false,
   "ping": "pong"
}
worker3 | SUCCESS => {
   "changed": false,
   "ping": "pong"
}
```

## Run the Ansible Playbook

1. **Navigate to the Ansible Directory:**
   ```bash
   cd ansible
   ```

2. **Run the Playbook:**
   Execute the Ansible playbook to install dependencies, Docker, Helm, and k3s on all nodes.
   ```bash
   ansible-playbook playbooks/site.yaml
   ```

**You can run it again at any time.** It installs what is missing and puts settings back that someone changed. A second run says `changed=0`. It does not update what is installed: the [monthly patching](../helm/patching/monthly-patching.md) does that.

To see what it would do, without doing it: `ansible-playbook playbooks/site.yaml --check --diff`

The versions of everything that does not come from `apt`, such as k3s, are in [`group_vars/all.yaml`](./group_vars/all.yaml). The playbooks never go back to an older one.

## Available Playbooks

The following playbooks are available in the `playbooks/` directory:

| Playbook | Description |
|----------|-------------|
| `site.yaml` | Main playbook that orchestrates all deployments |
| `deploy_cluster.yaml` | Sets up the complete Kubernetes cluster |
| `deploy_common.yaml` | Installs common dependencies |
| `deploy_ssh_security.yaml` | Allows SSH keys only, and installs fail2ban on all nodes |
| `deploy_fixed_ip.yaml` | Gives each Pi a permanent address that does not come from the router |
| `add_wifi.yaml` | Saves another Wi-Fi network on every Pi, before a move |
| `deploy_docker.yaml` | Installs Docker CE on all nodes |
| `deploy_helm.yaml` | Installs Helm package manager on master node |
| `deploy_kubernetes.yaml` | Deploys K3s master and worker nodes. [Moves its data to the SSD](#kubernetes-on-the-ssd) once |
| `deploy_mobile_user.yaml` | Creates the user `mobile` on the master, for [`kubectl` on a phone](#kubectl-on-a-phone) |
| `deploy_log_limits.yaml` | Sets how much each container on the Pis may log. Restarts k3s on one Pi at a time |
| `deploy_node_exporter.yaml` | Installs Prometheus Node Exporter for metrics |
| `deploy_postgres.yaml` | Installs and configures PostgreSQL database |
| `deploy_postgres_exporter.yaml` | Installs PostgreSQL Exporter for Prometheus |
| `deploy_fluent_bit.yaml` | Sends the PostgreSQL Pi's logs to Loki. Not part of `site.yaml`, since Loki must be running first |
| `deploy_coredns.yaml` | Configures CoreDNS for cluster hostname resolution |
| `deploy_s3_storage.yaml` | Mounts the SSD on the master and creates a folder for Garage and each app |
| `deploy_disk_health.yaml` | Checks the cards, the SSD and the files on them, see [the steps](roles/disk_health/README.md) |
| `deploy_backups.yaml` | Backs up the master every night, see [Backups](../../backups/README.md) |
| `deploy_patch.yaml` | Lets the [monthly patching](../helm/patching/monthly-patching.md) update the Pis. Run it once more after Argo is installed |
| `deploy_handrail.yaml` | Creates the database of [Handrail](../handrail/README.md), and lets its buttons reach the Pis. Run it once more after its chart is installed |
| `patch.yaml` | Does that patching now. Not part of `site.yaml` |

## Roles

Each playbook uses modular roles located in the `roles/` directory:

- **cluster**: Kubernetes cluster initialization and configuration
- **backup**: Nightly backups and monthly restore tests. In [`backups/`](../../backups/README.md), since the VM uses it too
- **common**: Common package installation
- **coredns**: CoreDNS configuration for hostname resolution
- **disk_health**: Checks for failing cards and damaged files
- **docker**: Docker CE installation and user configuration
- **fixed_ip**: Permanent addresses, cable and Wi-Fi failover, and `/etc/hosts`
- **fluent_bit**: Fluent Bit on the PostgreSQL Pi
- **helm**: Helm 3 installation
- **k3s_master**: K3s master node setup
- **k3s_worker**: K3s worker node configuration
- **log_limits**: Size limit for the logs of each container on the Pis
- **mobile_user**: Login for `kubectl` on a phone
- **node_exporter**: Prometheus Node Exporter installation
- **patch**: What the monthly patching may do on a Pi
- **release_binary**: Downloads one program, and checks its checksum
- **postgres**: PostgreSQL installation with custom data directory
- **postgres_exporter**: PostgreSQL Exporter for Prometheus monitoring
- **s3_storage**: SSD mount, and a folder for Garage and each app
- **ssh_security**: SSH keys only, and fail2ban

## Moving or Unplugging the Pis

Every Pi has two addresses:

| Address | From | Used for |
|---|---|---|
| `10.77.0.x` | The `fixed_ip` role. Never changes | Everything between the Pis: k3s, PostgreSQL, metrics |
| Something like `192.168.1.x` | The router. Can change at any time | Internet access only |

- **Power cut**: plug the Pis back in, in any order. They retry until they find each other.
- **New router, with cables**: plug them in. There is nothing to change.
- **New Wi-Fi**: save the network first, while the Pis are still reachable: `ansible-playbook playbooks/add_wifi.yaml`. If you have already moved, plug the Pis in with cables and run it then.
- **Cable unplugged**: the Pi switches to Wi-Fi with the same `10.77.0.x` address and restarts k3s. It switches back when the cable returns.

All the Pis must be on the same network as each other. Guest Wi-Fi often blocks devices from talking to each other, so avoid it.

If a router ever uses `10.77.0.x` itself, change `node_ip` in `hosts`, `machines` and `routes` in `../helm/networking/values.yaml`, and `allowedCidrs` in `../helm/gluetun/values.yaml`.

### Moving an Existing Cluster to Fixed Addresses

`deploy_kubernetes.yaml` does this once, the first time it runs after `deploy_fixed_ip.yaml`. etcd remembers the address it was created with, so the playbook stops k3s, copies its data, and tells etcd the new one. Services are down for a few minutes. If it fails, it puts the old data and settings back. It also works if the router has already changed and k3s will not start.

## Kubernetes on the SSD

On the master, `/var/lib/rancher/k3s` is a folder on the SSD. That is the database of Kubernetes, the container images, and the copies of the database. It was on the microSD card before. etcd writes all the time, and stops when the card keeps it waiting for too long, which restarted Kubernetes.

`deploy_kubernetes.yaml` moves it once:

1. It copies most of it while Kubernetes runs, then stops Kubernetes and copies the rest. **The services on the master, `kubectl` and Traefik are away for a few minutes**
2. It compares every byte of the database, the certificates and the keys
3. It starts Kubernetes from the SSD. If anything fails, it puts everything back on the card

The old data stays on the card, in `/var/lib/rancher/k3s-on-card`. Delete it after a week or two without problems. It holds secrets that are not encrypted:

```bash
ssh master 'findmnt /var/lib/rancher/k3s && sudo rm -rf /var/lib/rancher/k3s-on-card'
```

**Now Kubernetes needs the SSD.** Without it, k3s does not start, so that it never creates an empty cluster on the card. Plug the SSD into a **blue USB 3 port**: see [The SSD Is Missing](roles/disk_health/README.md#the-ssd-is-missing).

The same playbook also encrypts the secrets inside the database, once.

## SSH Security

`deploy_ssh_security.yaml` turns off password logins and installs [fail2ban](https://github.com/fail2ban/fail2ban). Five failed logins in ten minutes block an address from SSH for an hour. Each repeat doubles that, up to a week.

The Pis' own `10.77.0.x` addresses are never blocked. Everyone on Tailscale reaches SSH through one of them, so blocking it would lock out all of your devices.

```bash
ansible all -m command -a "fail2ban-client status sshd"
ansible all -m command -a "fail2ban-client unban <address>"
```

If your own computer gets blocked at home, connect through Tailscale instead: `ssh pi@master.homecloud.internal`

## kubectl on a Phone

`deploy_mobile_user.yaml` creates the user `mobile` on the master. Its welcome message is only the logo, which fits a narrow screen, and `kubectl` and `k` work without `sudo`.

1. Make a key in an SSH app, such as Termius, and add its public half to `mobile_user_keys` in [`roles/mobile_user/defaults/main.yaml`](./roles/mobile_user/defaults/main.yaml)
2. Run `ansible-playbook playbooks/deploy_mobile_user.yaml`
3. Turn on Tailscale on the phone, and connect to `mobile@master.homecloud.internal`

**Such a phone controls the whole cluster.** If you lose it, remove its key, run the playbook again, and remove the phone from Tailscale.

## Playbook Details

### Docker Installation (`deploy_docker.yaml`)

- Adds Docker GPG key and APT repository for ARM64
- Installs `docker-ce`, `docker-ce-cli`, and `containerd.io`
- Adds user to Docker group for sudo-less management

### Kubernetes Setup (`deploy_kubernetes.yaml`)

- Installs K3s on master node and initializes cluster
- Retrieves join token for worker nodes
- Configures worker nodes to join the cluster
- Saves the admin login in `~/.kube/k3sconfig`, and keeps the server address you chose there

### PostgreSQL Setup (`deploy_postgres.yaml`)

- Installs PostgreSQL on dedicated database node
- Mounts largest available drive to `/mnt/postgres_data`
- Configures `postgresql.conf` and `pg_hba.conf` for cluster access
- Sets up peer authentication for local access
- Creates custom systemd service for PostgreSQL

### Monitoring Setup

- **Node Exporter** (`deploy_node_exporter.yaml`): Collects system metrics on all nodes
- **PostgreSQL Exporter** (`deploy_postgres_exporter.yaml`): Exports PostgreSQL metrics for Prometheus
- **Fluent Bit** (`deploy_fluent_bit.yaml`): Sends the logs of PostgreSQL, SSH, and fail2ban to Loki. Run it after the Helm charts, see the [Fluent Bit chart](../helm/fluent-bit/README.md)

### CoreDNS Configuration (`deploy_coredns.yaml`)

- Configures CoreDNS to resolve cluster hostnames
- Enables Kubernetes pods to resolve `master`, `worker1-3`, and `postgres` hostnames
- Essential for Prometheus scrape targets and inter-service communication

## Verification

Make sure when running the script, that if you are asked about the contents of `ssh_config`, you elect to keep your current configuration. After running the playbook, you can verify that Docker, Helm, Kubernetes, and Node Exporter are correctly installed and running on all nodes.

1. **Verify Docker Installation**
   Check Docker Version:
   ```bash
   ansible all -m shell -a "docker --version"
   ```

   Expected Output:
   ```bash
   master | CHANGED | rc=0 >>
   Docker version 20.10.7, build f0df350
   worker1 | CHANGED | rc=0 >>
   Docker version 20.10.7, build f0df350
   worker2 | CHANGED | rc=0 >>
   Docker version 20.10.7, build f0df350
   worker3 | CHANGED | rc=0 >>
   Docker version 20.10.7, build f0df350
   ```

2. **Verify Helm Installation**
   Check Helm Version:
   ```bash
   ansible master_node -m shell -a "helm version --short"
   ```

   Expected Output:
   ```bash
   master | CHANGED | rc=0 >>
   v3.6.3+g22079b6
   ```

3. **Verify Kubernetes Installation**
   On the master node, run the following command to check the status of all nodes in the cluster:
   ```bash
   kubectl get nodes
   ```

   Expected Output:
   ```bash
   NAME       STATUS   ROLES                  AGE   VERSION
   master     Ready    control-plane,master   10m   v1.21.1+k3s1
   worker1    Ready    <none>                 10m   v1.21.1+k3s1
   worker2    Ready    <none>                 10m   v1.21.1+k3s1
   worker3    Ready    <none>                 10m   v1.21.1+k3s1
   ```

4. **Verify Node Exporter Installation**
   Check the status of the Node Exporter service on all nodes:
   ```bash
   ansible all -m shell -a "systemctl is-active node_exporter" -b
   ```

   Expected Output (truncated/abbreviated): 
   ```bash
   master | CHANGED | rc=0 >>
   ● node_exporter.service - Node Exporter
      Loaded: loaded (/etc/systemd/system/node_exporter.service; enabled; preset: enabled)
      Active: active (running) since <date>; <time> ago
      Main PID: <PID> (node_exporter)
         Tasks: <number>
      Memory: <memory>
         CPU: <CPU>
      CGroup: /system.slice/node_exporter.service
               └─<PID> /usr/local/bin/node_exporter
   ```
   The `<date>`, `<time>`, `<PID>`, `<number>`, `<memory>`, and `<CPU>` will be replaced by actual values when run. This abbreviated output indicates that Node Exporter is active and running.
   
### Troubleshooting

If you encounter any issues during the installation or verification steps, you can check the logs for more details:

**Ansible Logs:**
Check the output of the Ansible playbook run for any error messages or failed tasks.

**Docker Logs:**
On any node, you can check the Docker logs using the following command:

```bash
sudo journalctl -u docker.service
```

**Kubernetes Logs:**
On the master node, you can check the Kubernetes logs using the following command:

```bash
sudo journalctl -u k3s
```

**cgroup Settings:**

Ensure that cgroups are enabled. This is necessary in order for k3s to run. You can check this by running `cat /proc/cgroups` on each node to see if the memory group is enabled.

```bash
cat /proc/cgroups
```

Verify that the memory cgroup is enabled. The output should include a line similar to:

```plaintext
memory  0       126       1
```

Additionally, compare the output of your `cmdline.txt` file to ensure it has the necessary parameters for cgroup settings. The file should contain:

```plaintext
cgroup_enable=cpuset cgroup_enable=memory cgroup_memory=1
```

You can check the `cmdline.txt` file by running:

```bash
cat /boot/firmware/cmdline.txt
```

Ensure that the parameters are all on one line.
