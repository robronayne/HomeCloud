"""The healthy HomeCloud: its machines, what runs in Kubernetes, and what each exporter reports.

Names and labels are those of the real sources: the jobs, the operator and the exporters. Scenarios break this, see faults.py.
"""
import hashlib
import math
import os
import time

from .kube import stamp, set_condition
from .model import Machine, noise

DAY = 86400
GB = 1024 ** 3

# The network of the real Pis, or another one when several stacks run beside each other
NET = os.environ.get("SIM_NET", "10.77.0")

MACHINES = [
    ("master", "master", f"{NET}.10", 22),
    ("worker1", "worker", f"{NET}.11", 22),
    ("worker2", "worker", f"{NET}.12", 22),
    ("worker3", "worker", f"{NET}.13", 22),
    ("postgres", "postgres", f"{NET}.20", 22),
    ("vm", "vm", "vm.networking.svc.cluster.local", 2222),
]
NODES = ["master", "worker1", "worker2", "worker3"]

# namespace, name, node, the claim it keeps its data in (with its size in GB), restarts so far
DEPLOYMENTS = [
    ("apps", "filebrowser", "worker1", 1, 0), ("apps", "syncthing", "worker3", 2, 0),
    ("argo", "argo-workflows-workflow-controller", "worker2", 0, 1),
    ("cert-manager", "cert-manager", "worker2", 0, 0),
    ("dns", "pihole", "worker1", 1, 0),
    ("external-secrets", "external-secrets", "worker3", 0, 0),
    ("flux-system", "source-controller", "worker2", 0, 0), ("flux-system", "helm-controller", "worker2", 0, 2),
    ("homecloud", "homecloud-operator", "worker3", 0, 0),
    ("kube-system", "coredns", "master", 0, 0), ("kube-system", "traefik", "master", 0, 0),
    ("kyverno", "kyverno-admission-controller", "worker2", 0, 0),
    ("monitoring", "alertmanager", "worker2", 0, 0), ("monitoring", "glance", "worker3", 0, 0),
    ("monitoring", "grafana", "worker3", 1, 0), ("monitoring", "handrail", "worker1", 0, 0),
    ("monitoring", "kube-state-metrics", "worker3", 0, 0), ("monitoring", "loki", "worker2", 5, 0),
    ("monitoring", "ntfy", "worker1", 1, 0), ("monitoring", "prometheus", "worker2", 3, 0),
    ("monitoring", "uptime-kuma", "worker1", 1, 0),
    ("networking", "networking-tailscale", "worker1", 0, 0),
    ("portainer", "portainer", "worker3", 1, 0),
    ("storage", "garage", "worker3", 10, 0),
    ("vault", "cluster-secrets", "worker1", 0, 0), ("vault", "vaultwarden", "worker1", 1, 0),
    ("vpn", "gluetun", "worker2", 0, 0),
]
DAEMONSETS = [("kube-system", "cilium"), ("falco", "falco"), ("monitoring", "fluent-bit")]

# The job in Prometheus, and the workload whose pods it scrapes. See podScrapeConfigs of the chart
POD_JOBS = {
    "kube-state-metrics": ("monitoring", "kube-state-metrics"), "uptime-kuma": ("monitoring", "uptime-kuma"),
    "traefik": ("kube-system", "traefik"), "tailscale": ("networking", "networking-tailscale"),
    "coredns": ("kube-system", "coredns"), "cert-manager": ("cert-manager", "cert-manager"),
    "garage": ("storage", "garage"), "loki": ("monitoring", "loki"), "fluent-bit": ("monitoring", "fluent-bit"),
    "cilium": ("kube-system", "cilium"), "hubble": ("kube-system", "cilium"), "falco": ("falco", "falco"),
    "kyverno": ("kyverno", "kyverno-admission-controller"), "homecloud-operator": ("homecloud", "homecloud-operator"),
    "handrail": ("monitoring", "handrail"),
}

# namespace, name of the ExternalSecret
SECRETS = [
    ("vpn", "protonvpn"), ("networking", "tailscale-auth"), ("vault", "vaultwarden-backup-aws"),
    ("monitoring", "machine-backup-aws"), ("monitoring", "grafana-admin"), ("dns", "pihole-admin"),
    ("monitoring", "pihole-admin"), ("apps", "syncthing-admin"), ("monitoring", "handrail-login"),
    ("monitoring", "handrail-database"), ("monitoring", "handrail-tailscale"), ("monitoring", "ntfy-login"),
]

# namespace, name, title, days until it expires, lifetime, days of reminder, what it verifies with
CREDENTIALS = [
    ("vpn", "protonvpn", "ProtonVPN key of the cluster", 200, "365d", "14d", True,
     "Make a new one at https://account.protonvpn.com/downloads and paste it in Handrail."),
    ("vpn", "protonvpn-vm", "ProtonVPN key of the VM", 230, "365d", "14d", False,
     "Make a new one at https://account.protonvpn.com/downloads and paste it in Handrail."),
    ("networking", "tailscale-auth", "Tailscale auth key", 61, "90d", "14d", False,
     "Handrail makes a new one."),
    ("monitoring", "grafana-admin", "Password of Grafana", 300, "365d", "14d", False, "Handrail makes a new one."),
    ("vault", "vaultwarden-backup-aws", "AWS key of the Vaultwarden backup", 150, "365d", "14d", False,
     "Make a new one at AWS and paste both halves in Handrail."),
    # A chore is in the same list, without an item in Vaultwarden
    ("monitoring", "restore-drill", "half-year proof that the backups can be restored", 120, "182d", "14d", False,
     "Restore one of each, and write down how long it took."),
]

VM_CONTAINERS = ["actual", "calibre", "calibre-web", "emby", "flaresolverr", "gluetun", "immich_s3_sync", "immich_server", "ombi", "papra",
                 "papra_backup", "prowlarr", "qbittorrent", "radarr", "readarr", "sonarr"]

PAGES = ["grafana", "handrail", "ntfy", "pihole", "vaultwarden", "portainer", "filebrowser", "syncthing", "glance", "uptime-kuma"]

DEVICES = [
    ("robs-phone", "iOS", "100.76.204.83", "rob@example.com", True, []),
    ("robs-laptop", "macOS", "100.101.17.4", "rob@example.com", True, []),
    ("guest-tablet", "android", "100.88.31.20", "guest@example.com", True, []),
    ("homecloud", "linux", "100.64.0.10", "rob@example.com", True, ["tag:homecloud"]),
]


def short(text, length=5):
    return hashlib.md5(text.encode()).hexdigest()[:length]


def build(world):
    now = time.time()
    for name, role, address, port in MACHINES:
        world.machines[name] = Machine(name, role, address, port)
    objects(world, now)
    metrics(world, now)
    units(world, now)
    world.devices = [{"nodeId": "n" + short(name, 12), "id": str(abs(hash(name)) % 10 ** 12), "hostname": name, "name": f"{name}.tail1234.ts.net",
                      "os": system, "addresses": [address, "fd7a:115c:a1e0::" + short(name, 4)], "user": user, "tags": tags,
                      "online": online, "expired": False} for name, system, address, user, online, tags in DEVICES]
    world.people = [{"id": "u1001", "loginName": "rob@example.com", "displayName": "Rob", "role": "owner", "status": "active"},
                    {"id": "u1002", "loginName": "guest@example.com", "displayName": "Guest", "role": "member", "status": "active"}]


# ----------------------------------------------------------------------------------------------------------------------
# Kubernetes
# ----------------------------------------------------------------------------------------------------------------------
def pod_of(namespace, name, node, owner, started, restarts=0):
    suffix = f"{short(name, 9)}-{short(name + node)}" if owner == "ReplicaSet" else short(name + node)
    labels = {"app.kubernetes.io/name": name}
    if owner == "ReplicaSet":
        labels["pod-template-hash"] = short(name, 9)
    return {
        "metadata": {"namespace": namespace, "name": f"{name}-{suffix}", "labels": labels, "creationTimestamp": stamp(started),
                     "ownerReferences": [{"apiVersion": "apps/v1", "kind": owner, "name": name if owner == "DaemonSet" else f"{name}-{short(name, 9)}",
                                          "uid": short(name, 12), "controller": True}]},
        "spec": {"nodeName": node, "containers": [{"name": name, "image": f"registry.homecloud.internal/{name}:1.0.0"}]},
        "status": pod_status(node, name, started, True, restarts),
    }


def pod_status(node, container, started, ready, restarts=0, waiting=None, phase="Running"):
    conditions = [{"type": kind, "status": "True" if ready or kind in ("Initialized", "PodScheduled") else "False",
                   "lastTransitionTime": stamp(started)} for kind in ("Initialized", "Ready", "ContainersReady", "PodScheduled")]
    state = {"waiting": {"reason": waiting, "message": f"back-off restarting failed container {container}"}} if waiting else {"running": {"startedAt": stamp(started)}}
    last = {"terminated": {"exitCode": 1, "reason": "Error", "startedAt": stamp(started), "finishedAt": stamp(started + 3)}} if waiting else {}
    return {"phase": phase, "hostIP": f"{NET}.{10 + NODES.index(node)}" if node in NODES else "", "podIP": f"10.42.{NODES.index(node) if node in NODES else 9}.{int(short(container + node, 2), 16) % 250 + 2}",
            "startTime": stamp(started), "conditions": conditions,
            "containerStatuses": [{"name": container, "ready": bool(ready), "started": bool(ready), "restartCount": restarts,
                                   "image": f"registry.homecloud.internal/{container}:1.0.0", "imageID": "", "containerID": "containerd://" + short(container + node, 32),
                                   "state": state, "lastState": last}]}


def deployment_of(namespace, name, started):
    labels = {"app.kubernetes.io/name": name}
    return {
        "metadata": {"namespace": namespace, "name": name, "labels": labels, "creationTimestamp": stamp(started),
                     "annotations": {"deployment.kubernetes.io/revision": "1", "meta.helm.sh/release-name": name}},
        "spec": {"replicas": 1, "selector": {"matchLabels": labels}, "strategy": {"type": "Recreate"}, "revisionHistoryLimit": 3,
                 "progressDeadlineSeconds": 600,
                 "template": {"metadata": {"labels": labels}, "spec": {"containers": [{"name": name, "image": f"registry.homecloud.internal/{name}:1.0.0"}]}}},
        "status": {"observedGeneration": 1, "replicas": 1, "updatedReplicas": 1, "readyReplicas": 1, "availableReplicas": 1,
                   "conditions": [{"type": "Available", "status": "True", "reason": "MinimumReplicasAvailable", "message": "Deployment has minimum availability.",
                                   "lastTransitionTime": stamp(started), "lastUpdateTime": stamp(started)},
                                  {"type": "Progressing", "status": "True", "reason": "NewReplicaSetAvailable", "message": "ReplicaSet has successfully progressed.",
                                   "lastTransitionTime": stamp(started), "lastUpdateTime": stamp(started)}]},
    }


def objects(world, now):
    kube = world.kube
    old = now - 40 * DAY
    for name in ["default", "kube-system", *sorted({entry[0] for entry in DEPLOYMENTS} | {"falco"})]:
        kube.put("namespaces", {"metadata": {"name": name, "creationTimestamp": stamp(old)}, "status": {"phase": "Active"}})
    for index, name in enumerate(NODES):
        labels = {"kubernetes.io/hostname": name, "kubernetes.io/arch": "arm64", "kubernetes.io/os": "linux"}
        if name == "master":
            labels["node-role.kubernetes.io/control-plane"] = "true"
        node = {"metadata": {"name": name, "labels": labels, "creationTimestamp": stamp(old)},
                "spec": {"podCIDR": f"10.42.{index}.0/24"},
                "status": {"addresses": [{"type": "InternalIP", "address": f"{NET}.{10 + index}"}, {"type": "Hostname", "address": name}],
                           "nodeInfo": {"kubeletVersion": "v1.37.4+k3s1", "kernelVersion": "6.12.25+rpt-rpi-2712", "osImage": "Debian GNU/Linux 13 (trixie)",
                                        "containerRuntimeVersion": "containerd://2.1.4-k3s1", "architecture": "arm64", "operatingSystem": "linux",
                                        "machineID": short(name, 32), "systemUUID": short(name, 32), "bootID": world.machines[name].boot_id, "kubeProxyVersion": ""},
                           "capacity": {"cpu": "4", "memory": "8128136Ki", "pods": "110"}, "allocatable": {"cpu": "4", "memory": "8128136Ki", "pods": "110"}}}
        set_condition(node, "Ready", "True", "KubeletReady", "kubelet is posting ready status", at=old)
        kube.put("nodes", node)

    for namespace, name, node, claim, restarts in DEPLOYMENTS:
        started = now - (3 + int(short(name, 2), 16) % 20) * DAY
        kube.put("deployments", deployment_of(namespace, name, started))
        kube.put("pods", pod_of(namespace, name, node, "ReplicaSet", started, restarts))
        if claim:
            kube.put("persistentvolumeclaims", {
                "metadata": {"namespace": namespace, "name": name, "creationTimestamp": stamp(old),
                             "annotations": {"volume.kubernetes.io/selected-node": node, "volume.beta.kubernetes.io/storage-provisioner": "rancher.io/local-path"}},
                "spec": {"accessModes": ["ReadWriteOnce"], "storageClassName": "local-path", "resources": {"requests": {"storage": f"{claim}Gi"}}},
                "status": {"phase": "Bound", "capacity": {"storage": f"{claim}Gi"}}})
            used = int(claim * GB * (0.2 + int(short(name, 2), 16) / 640))
            budget = {"metadata": {"namespace": namespace, "name": name, "creationTimestamp": stamp(old)},
                      "spec": {"claimName": name, "softLimit": f"{claim}Gi", "hardLimit": f"{claim + 1}Gi", "stop": [f"Deployment/{name}"]},
                      "status": {"phase": "Within", "used": str(used), "node": node, "measuredAt": stamp(now - 240)}}
            set_condition(budget, "Measured", "True", "Measured", "Measured on " + node, at=old)
            kube.put("volumebudgets", budget)
    for namespace, name in DAEMONSETS:
        labels = {"app.kubernetes.io/name": name}
        if name == "cilium":
            labels["k8s-app"] = "cilium"
        kube.put("daemonsets", {
            "metadata": {"namespace": namespace, "name": name, "labels": labels, "creationTimestamp": stamp(old)},
            "spec": {"selector": {"matchLabels": labels}, "template": {"metadata": {"labels": labels}, "spec": {"containers": [{"name": name, "image": f"registry.homecloud.internal/{name}:1.0.0"}]}}},
            "status": {"desiredNumberScheduled": 4, "currentNumberScheduled": 4, "numberReady": 4, "numberAvailable": 4, "updatedNumberScheduled": 4, "numberMisscheduled": 0, "observedGeneration": 1}})
        for node in NODES:
            kube.put("pods", pod_of(namespace, name, node, "DaemonSet", now - 9 * DAY))

    # The nightly backup of Vaultwarden, and its last three runs
    last_night = now - (now % DAY) - 14 * 3600 + (DAY if now % DAY > 10 * 3600 else 0)
    last_night -= DAY if last_night > now else 0
    job_spec = {"backoffLimit": 1, "template": {"metadata": {"labels": {"app.kubernetes.io/name": "vaultwarden-backup"}},
                                                "spec": {"restartPolicy": "Never", "containers": [{"name": "backup", "image": "registry.homecloud.internal/vaultwarden-backup:1.0.0"}]}}}
    kube.put("cronjobs", {
        "metadata": {"namespace": "vault", "name": "vaultwarden-backup", "creationTimestamp": stamp(old)},
        "spec": {"schedule": "0 10 * * *", "concurrencyPolicy": "Forbid", "suspend": False, "successfulJobsHistoryLimit": 3, "failedJobsHistoryLimit": 3,
                 "jobTemplate": {"metadata": {}, "spec": job_spec}},
        "status": {"lastScheduleTime": stamp(last_night), "lastSuccessfulTime": stamp(last_night + 95)}})
    for back in range(3):
        started = last_night - back * DAY
        job = {"metadata": {"namespace": "vault", "name": f"vaultwarden-backup-{int(started // 60)}", "creationTimestamp": stamp(started),
                            "labels": {"app.kubernetes.io/name": "vaultwarden-backup"}},
               "spec": job_spec, "status": {"startTime": stamp(started), "completionTime": stamp(started + 95), "succeeded": 1}}
        set_condition(job, "Complete", "True", "CompletionsReached", "Reached expected number of succeeded pods", at=started + 95)
        kube.put("jobs", job)

    for namespace, name in SECRETS:
        secret = {"metadata": {"namespace": namespace, "name": name, "creationTimestamp": stamp(old), "annotations": {}},
                  "spec": {"refreshInterval": "20m", "secretStoreRef": {"name": "vaultwarden", "kind": "ClusterSecretStore"}, "target": {"name": name}},
                  "status": {"refreshTime": stamp(now - 400 - int(short(name, 2), 16)), "syncedResourceVersion": "1-" + short(name, 8), "binding": {"name": name}}}
        set_condition(secret, "Ready", "True", "SecretSynced", "secret synced", at=old)
        kube.put("externalsecrets", secret)

    for namespace, name, title, days, lifetime, remind, verify, text in CREDENTIALS:
        item = {"metadata": {"namespace": namespace, "name": name, "creationTimestamp": stamp(old)},
                "spec": {"displayName": title, "secretName": name, "vaultItem": name, "lifetime": lifetime, "remindBefore": remind, "help": text,
                         "runbook": {"protonvpn": "cluster/helm/gluetun/vpn-keys.md", "protonvpn-vm": "cluster/helm/gluetun/vpn-keys.md", "restore-drill": "backups/restore-drill.md"}.get(name, "")},
                "status": {"changedAt": stamp(now - 100 * DAY), "expiresAt": stamp(now + days * DAY), "fingerprint": short(name, 16)}}
        if verify:
            item["spec"]["verify"] = {"deployment": "gluetun"}
            item["status"].update(verified="Passed", verifiedAt=stamp(now - 100 * DAY + 90))
        set_condition(item, "ExpiryKnown", "True", "Known", f"Expires on {stamp(now + days * DAY)[:10]}", at=old)
        kube.put("expiringcredentials", item)

    for namespace in ("apps", "argo", "external-secrets", "monitoring", "portainer", "storage"):
        egress = {"metadata": {"namespace": namespace, "name": "vpn", "creationTimestamp": stamp(old)},
                  "spec": {"proxy": "http://gluetun.vpn.svc.cluster.local:8888"},
                  "status": {"result": "Safe", "leaks": 0, "tested": "6 pods tried, none got out", "run": 40,
                             "testedAt": stamp(now - 3 * 3600 - int(short(namespace, 2), 16) * 10), "answeredAt": stamp(now - 3 * 3600 - int(short(namespace, 2), 16) * 10)}}
        set_condition(egress, "LockedDown", "True", "PolicyInPlace", "The network policy is in place", at=old)
        set_condition(egress, "Tested", "True", "Safe", "No test pod reached the internet without the VPN", at=now - 3 * 3600)
        kube.put("vpnegresses", egress)

    for namespace, name, _, _, _ in DEPLOYMENTS:
        if name in PAGES or name in ("prometheus", "loki", "alertmanager", "garage"):
            service = {"metadata": {"namespace": namespace, "name": name, "creationTimestamp": stamp(old)},
                       "spec": {"displayName": name.capitalize(), "port": "http"}, "status": {"host": f"{name}.homecloud.internal"}}
            for part in ("Address", "Check", "Tile"):
                set_condition(service, part, "True", "Created", f"The {part.lower()} is there", at=old)
            set_condition(service, "Ready", "True", "Ready", "All of it is there", at=old)
            kube.put("homeservices", service)

    for namespace, name in [("kube-system", "homecloud-internal"), ("monitoring", "handrail-tls")]:
        certificate = {"metadata": {"namespace": namespace, "name": name, "creationTimestamp": stamp(old)},
                       "spec": {"secretName": name, "duration": "2160h", "renewBefore": "720h", "dnsNames": ["*.homecloud.internal"],
                                "issuerRef": {"name": "homecloud-ca", "kind": "ClusterIssuer", "group": "cert-manager.io"}},
                       "status": {"notBefore": stamp(now - 35 * DAY), "notAfter": stamp(now + 55 * DAY), "renewalTime": stamp(now + 25 * DAY), "revision": 7}}
        set_condition(certificate, "Ready", "True", "Ready", "Certificate is up to date and has not expired", at=now - 35 * DAY)
        kube.put("certificates", certificate)

    for namespace, name, _, _, _ in DEPLOYMENTS:
        if namespace in ("kube-system", "flux-system"):
            continue
        release = {"metadata": {"namespace": "flux-system", "name": name, "creationTimestamp": stamp(old)},
                   "spec": {"interval": "10m", "targetNamespace": namespace, "chart": {"spec": {"chart": f"./cluster/helm/{name}", "sourceRef": {"kind": "GitRepository", "name": "flux-system"}}}},
                   "status": {"lastAttemptedRevision": "1.0.0+" + short(name, 12), "history": [{"chartVersion": "1.0.0", "appVersion": "1.0.0", "status": "deployed",
                                                                                                 "firstDeployed": stamp(old), "lastDeployed": stamp(now - 2 * DAY - int(short(name, 2), 16) * 600)}]}}
        set_condition(release, "Ready", "True", "UpgradeSucceeded", f"Helm upgrade succeeded for release {namespace}/{name}.v7 with chart {name}@1.0.0", at=now - 2 * DAY - int(short(name, 2), 16) * 600)
        kube.put("helmreleases", release)
    commit = "3f9c2d7a41b8e6055d1c9a7be0f2346a8c1d5e90"
    repository = {"metadata": {"namespace": "flux-system", "name": "flux-system", "creationTimestamp": stamp(old), "annotations": {}},
                  "spec": {"interval": "5m", "url": "https://github.com/robronayne/HomeCloud", "ref": {"branch": "main"}},
                  "status": {"artifact": {"revision": f"main@sha1:{commit}", "lastUpdateTime": stamp(now - 2 * DAY)}, "observedGeneration": 1}}
    set_condition(repository, "Ready", "True", "Succeeded", f"stored artifact for revision 'main@sha1:{commit}'", at=now - 2 * DAY)
    kube.put("gitrepositories", repository)

    # The monthly patching, and its last run
    steps = ["check", "postgres", "worker1", "worker2", "worker3", "master", "verify"]
    template = {"entrypoint": "patch", "serviceAccountName": "patching", "templates": [{"name": "patch", "steps": [[{"name": step, "template": "machine"}] for step in steps]},
                                                                                        {"name": "machine", "container": {"image": "registry.homecloud.internal/patching:1.0.0"}}]}
    month_start = now - 19 * DAY
    kube.put("cronworkflows", {"metadata": {"namespace": "argo", "name": "patching", "creationTimestamp": stamp(old)},
                               "spec": {"schedule": "0 11 1 * *", "concurrencyPolicy": "Forbid", "workflowSpec": template},
                               "status": {"lastScheduledTime": stamp(month_start), "succeeded": 5, "failed": 0}})
    world.facts["patching_steps"] = steps
    world.facts["patching_last"] = month_start
    world.facts["patching_spec"] = template


# ----------------------------------------------------------------------------------------------------------------------
# What the exporters say
# ----------------------------------------------------------------------------------------------------------------------
def daily(base, swing, key):
    """Warmer in the afternoon, and a little different on each machine."""
    return lambda at: base + swing * math.sin((at % DAY) / DAY * 2 * math.pi - 2.2) + 0.6 * noise(key, at, 300)


def node_exporter(world, target, name, role, now):
    seed = int(short(name, 2), 16) / 255
    target.gauge("node_thermal_zone_temp", daily(47 + 6 * seed, 2.5, name), wobble=0.4, type="cpu-thermal", zone="0")
    target.gauge("node_hwmon_in_lcrit_alarm_volts", 0, chip="platform_rpi_volt", sensor="in0")
    target.gauge("node_hwmon_pwm", 96 + int(40 * seed), chip="platform_cooling_fan", sensor="pwm1")
    total = (16 if role == "vm" else 8) * GB
    target.gauge("node_memory_MemTotal_bytes", total)
    target.gauge("node_memory_MemAvailable_bytes", total * (0.45 + 0.25 * seed), wobble=total * 0.01)
    target.gauge("node_boot_time_seconds", world.machines[name].booted_at)
    target.gauge("node_load1", 0.4 + seed, wobble=0.15)
    for cpu in range(4):
        target.counter("node_cpu_seconds_total", 0.86 - 0.1 * seed, cpu=cpu, mode="idle")
        target.counter("node_cpu_seconds_total", 0.09 + 0.07 * seed, cpu=cpu, mode="user")
        target.counter("node_cpu_seconds_total", 0.04 + 0.03 * seed, cpu=cpu, mode="system")
    mounts = {"/": ("/dev/mmcblk0p2", 58, 0.38 + 0.2 * seed)}
    disks = ["mmcblk0"]
    if role == "master":
        mounts["/mnt/ssd"] = ("/dev/sda1", 458, 0.31)
        disks.append("sda")
    if role == "postgres":
        mounts["/mnt/postgres_data"] = ("/dev/mmcblk0p3", 56, 0.22)
    if role == "vm":
        mounts = {"/": ("/dev/sdc", 250, 0.41), "/mnt/media": ("/dev/sdd1", 3700, 0.63)}
        disks = ["sdc", "sdd"]
    for mount, (device, size, used) in mounts.items():
        labels = {"mountpoint": mount, "device": device, "fstype": "ext4"}
        target.gauge("node_filesystem_size_bytes", size * GB, deep=True, **labels)
        target.gauge("node_filesystem_avail_bytes", size * GB * (1 - used), deep=True, **labels)
        target.gauge("node_filesystem_readonly", 0, **labels)
        target.gauge("node_filesystem_device_error", 0, **labels)
    for disk in disks:
        target.counter("node_disk_written_bytes_total", 90_000 + 400_000 * seed, device=disk)
        target.counter("node_disk_read_bytes_total", 20_000 + 60_000 * seed, device=disk)
    target.counter("node_network_transmit_bytes_total", 60_000 + 90_000 * seed, device="eth0")
    target.counter("node_network_receive_bytes_total", 80_000 + 90_000 * seed, device="eth0")

    # From the textfile collector: what the jobs on the machine write down about themselves
    target.gauge("homecloud_patch_success", 1)
    target.gauge("homecloud_patch_last_success_timestamp_seconds", world.facts["patching_last"] + 600 * (1 + MACHINES.index(next(entry for entry in MACHINES if entry[0] == name))), deep=True)
    if role == "vm":
        return
    quarter = lambda at: at - at % 900 + 40  # noqa: E731
    for mount in ["/", "/boot/firmware", *[extra for extra in mounts if extra != "/"]]:
        target.gauge("homecloud_disk_mounted", 1, mount=mount)
        if mount == "/boot/firmware":
            continue
        target.gauge("homecloud_disk_filesystem_errors", 0, mount=mount)
        target.gauge("homecloud_disk_write_test_success", 1, mount=mount)
        target.gauge("homecloud_disk_write_test_seconds", 0.21 + 0.2 * seed, wobble=0.05, mount=mount)
    target.gauge("homecloud_disk_write_test_last_run_timestamp_seconds", lambda at: min(quarter(at), at) if quarter(at) <= at else quarter(at) - 900)
    for disk in disks:
        target.gauge("homecloud_disk_read_errors", 0, disk=disk)
        if disk.startswith("sd"):
            target.gauge("homecloud_disk_smart_healthy", 1, disk=disk)
            target.gauge("homecloud_disk_smart_temperature_celsius", 38, wobble=1.5, disk=disk)
            target.gauge("homecloud_disk_smart_bad_sectors", 0, disk=disk)
    target.gauge("homecloud_disk_read_last_run_timestamp_seconds", now - 11 * DAY - 3600 * seed)
    for kind in ("system", "images", "databases", "files"):
        target.gauge("homecloud_disk_damaged_files", 0, deep=True, kind=kind)
    target.gauge("homecloud_disk_files_last_run_timestamp_seconds", now - 3 * DAY - 3600 * seed)


def backup(target, title, now, size, hour):
    last = now - (now % DAY) + hour * 3600
    last -= DAY if last > now - 600 else 0
    nightly = lambda at, shift=0: (at - (at - hour * 3600 - 300) % DAY) + shift  # noqa: E731
    target.gauge("homecloud_backup_success", 1, backup=title)
    target.gauge("homecloud_backup_last_run_timestamp_seconds", lambda at: nightly(at, 180), backup=title, deep=True)
    target.gauge("homecloud_backup_last_success_timestamp_seconds", lambda at: nightly(at, 180), backup=title, deep=True)
    target.gauge("homecloud_backup_size_bytes", lambda at: size * (1 + 0.002 * ((at - now) / DAY)), backup=title, deep=True)


def metrics(world, now):
    for name, role, _, _ in MACHINES:
        if role == "vm":
            continue
        node_exporter(world, world.target("raspberry-pi-nodes", f"{name}:9100", machine=name), name, role, now)
    master = world.node("master")
    backup(master, "Kubernetes database backup", now, 310e6, 9)
    backup(master, "SSD apps backup", now, 4.1e9, 9.5)

    vm = world.target("vm", "vm:9100", machine="vm")
    node_exporter(world, vm, "vm", "vm", now)
    backup(vm, "Actual backup", now, 6.2e6, 11)
    backup(vm, "VM settings backup", now, 48e6, 11.2)
    for title, size in (("Immich upload to us-west-1", 210e9), ("Immich upload to us-west-2", 210e9), ("Immich database dump", 390e6),
                        ("Papra upload to us-west-1", 1.2e9), ("Papra upload to us-west-2", 1.2e9)):
        backup(vm, title, now, size, 10)
    vm.gauge("homecloud_update_success", 1)
    vm.gauge("homecloud_heartbeat_last_received_timestamp_seconds", lambda at: at - at % 300 + 4 if at % 300 >= 4 else at - at % 300 - 296)
    vm.gauge("homecloud_restore_test_success", 1, test="Immich")
    vm.gauge("homecloud_restore_test_last_run_timestamp_seconds", now - 12 * DAY, test="Immich", deep=True)
    vm.gauge("homecloud_restore_test_last_success_timestamp_seconds", now - 12 * DAY, test="Immich", deep=True)
    vm.gauge("homecloud_restore_test_rows", 48213, test="Immich")
    containers = world.target("vm-containers", "vm:8081", machine="vm")
    for name in VM_CONTAINERS:
        seed = int(short(name, 2), 16) / 255
        containers.gauge("container_memory_working_set_bytes", (80 + 900 * seed) * 1024 * 1024, wobble=4e6, name=name, image=f"homecloud/{name}")
        containers.counter("container_cpu_usage_seconds_total", 0.01 + 0.08 * seed, name=name, image=f"homecloud/{name}")
        containers.gauge("container_last_seen", lambda at: at, name=name, image=f"homecloud/{name}")
        containers.gauge("container_start_time_seconds", now - 6 * DAY - 3600 * seed, name=name, image=f"homecloud/{name}")

    world.target("postgres", "postgres:9187", machine="postgres").gauge("pg_up", 1)

    for node in NODES:
        world.target("kubelet", f"{node}:10250", machine=node, derived="cadvisor")
    world.target("kube-state-metrics", None, workload=POD_JOBS["kube-state-metrics"], honor=True, derived="kube-state-metrics")
    world.target("homecloud-operator", None, workload=POD_JOBS["homecloud-operator"], honor=True, derived="operator")
    world.target("cert-manager", None, workload=POD_JOBS["cert-manager"], derived="cert-manager")
    world.target("handrail", None, workload=POD_JOBS["handrail"])  # Passed on to the real one, see exporters.py

    kuma = world.target("uptime-kuma", None, workload=POD_JOBS["uptime-kuma"])
    for page in [*PAGES, "Emby", "Immich", "Sonarr", "Radarr"]:
        kuma.gauge("monitor_status", 1, monitor_name=page, monitor_type="http", monitor_url=f"https://{page.lower()}.homecloud.internal", monitor_hostname="null", monitor_port="null")
        kuma.gauge("monitor_response_time", 40 + int(short(page, 2), 16) / 4, wobble=6, monitor_name=page, monitor_type="http")
    kuma.gauge("monitor_status", 1, monitor_name="Cluster", monitor_type="group", monitor_url="https://", monitor_hostname="null", monitor_port="null")

    traefik = world.target("traefik", None, workload=POD_JOBS["traefik"])
    for namespace, name, _, _, _ in DEPLOYMENTS:
        if name in PAGES:
            service = f"{namespace}-{name}-80@kubernetes"
            traefik.counter("traefik_service_requests_total", 0.05 + int(short(name, 2), 16) / 900, code="200", method="GET", protocol="http", service=service)
            traefik.counter("traefik_service_requests_total", 0.0004, code="401", method="POST", protocol="http", service=service)

    tailnet = world.target("tailscale", None, workload=POD_JOBS["tailscale"])
    for name, system, address, _, online, _ in DEVICES:
        if name == "homecloud":
            continue
        tailnet.gauge("tailnet_device_online", int(online), device=name, os=system, address=address)
        tailnet.gauge("tailnet_device_direct", int(online), device=name, os=system, address=address)

    loki = world.target("loki", None, workload=POD_JOBS["loki"])
    loki.counter("loki_distributor_bytes_received_total", 25e6 / DAY, tenant="fake")
    loki.counter("loki_distributor_lines_received_total", 0.9, tenant="fake")
    loki.gauge("loki_ingester_memory_streams", 61, tenant="fake")
    loki.gauge("loki_compactor_apply_retention_last_successful_run_timestamp_seconds", lambda at: at - at % 600 - 20)

    world.target("coredns", None, workload=POD_JOBS["coredns"]).counter("coredns_dns_requests_total", 3.1, server="dns://:53", zone=".", proto="udp", family="1", type="A")
    world.target("garage", None, workload=POD_JOBS["garage"]).gauge("cluster_healthy", 1)
    world.target("kyverno", None, workload=POD_JOBS["kyverno"]).counter("kyverno_admission_requests_total", 0.02, resource_kind="Pod", request_allowed="true")
    for node in NODES:
        world.target("fluent-bit", node, workload=POD_JOBS["fluent-bit"]).counter("fluentbit_input_records_total", 0.3, name="systemd.0")
        world.target("cilium", node, workload=POD_JOBS["cilium"]).gauge("cilium_controllers_failing", 0)
        world.target("hubble", node, workload=POD_JOBS["hubble"]).counter("hubble_flows_processed_total", 4.0, type="Trace", verdict="FORWARDED", protocol="TCP", subtype="to-endpoint")
        falco = world.target("falco", node, workload=POD_JOBS["falco"])
        # Notices only. A rule of priority 0 to 4 has no count until the first time it matches
        falco.counter("falcosecurity_falco_rules_matches_total", 1 / 7200, rule_name="Read sensitive file untrusted", priority="5", source="syscall", tag_container="true")
        falco.gauge("falcosecurity_falco_cpu_usage_ratio", 0.02, wobble=0.004)
        falco.counter("falcosecurity_scap_n_evts_total", 2100)


# ----------------------------------------------------------------------------------------------------------------------
# What the machines answer
# ----------------------------------------------------------------------------------------------------------------------
def iso(at):
    return time.strftime("%Y-%m-%dT%H:%M:%S+0000", time.gmtime(at))


def units(world, now):
    for name, role, _, _ in MACHINES:
        machine = world.machines[name]
        machine.facts.update(throttled="0x0", ssd="mounted" if role == "master" else None, k3s_before=role == "worker",
                             damaged=[], home_address="203.0.113.7", vpn_address="185.159.157.12", packages={})
        if role in ("master", "worker"):
            service = "k3s" if role == "master" else "k3s-agent"
            unit = machine.unit(service + ".service")
            unit.active, unit.takes = "active", 5
            unit.log = [(now - 9 * DAY + 40, f"Started {service}.service - Lightweight Kubernetes."),
                        (now - 3600, 'level=info msg="certificate CN=system:node:%s signed by CN=k3s-server-ca: notBefore=... notAfter=..."' % name),
                        (now - 600, 'I1230 kubelet.go:2500] "SyncLoop (PLEG): event for pod" node="%s"' % name)]
        for kind, ago in (("write", now % 900), ("files", 3 * DAY), ("read", 11 * DAY)):
            if role == "vm":
                break
            unit = machine.unit(f"homecloud-disk-check@{kind}.service")
            unit.takes = 3 if kind == "write" else 8
            unit.log = [(now - ago, f"INFO Checked {kind}: nothing wrong" if kind != "files" else "INFO Checked system: 0 damaged")]
        unit = machine.unit("homecloud-patch-run.service" if role != "vm" else "homecloud-patch.service")
        unit.takes = 12
        unit.log = [(world.facts["patching_last"] + 300, "Reading package lists..."), (world.facts["patching_last"] + 500, "0 upgraded, 0 newly installed, 0 to remove"),
                    (world.facts["patching_last"] + 560, "Patched. Nothing needs a restart")]
        machine.kernel = [(machine.booted_at + 3, "Booting Linux on physical CPU 0x0000000000 [0x414fd0b1]"),
                          (machine.booted_at + 9, "EXT4-fs (mmcblk0p2): mounted filesystem with ordered data mode"),
                          (now - 5000, "usb 2-1: reset SuperSpeed USB device number 2 using xhci-hcd" if role == "master" else "brcmfmac: brcmf_cfg80211_set_power_mgmt: power save enabled")]
        machine.previous_boot = [(machine.booted_at - 400, "systemd[1]: Stopping user sessions"), (machine.booted_at - 380, "systemd-shutdown[1]: Syncing filesystems and block devices.")]
    master, vm = world.machines["master"], world.machines["vm"]
    for job, title in (("kubernetes", "Kubernetes database backup"), ("ssd", "SSD apps backup")):
        unit = master.unit(f"homecloud-backup@{job}.service")
        unit.takes, unit.title = 8, title
        unit.log = [(now - 15 * 3600, f"Starting {title}"), (now - 15 * 3600 + 170, "upload: backup.tar.zst.age to s3://homecloud-backups-us-west-1/"), (now - 15 * 3600 + 180, f"{title} worked")]
    for job, title in (("actual", "Actual backup"), ("settings", "VM settings backup")):
        unit = vm.unit(f"homecloud-backup@{job}.service")
        unit.takes, unit.title = 8, title
        unit.log = [(now - 13 * 3600, f"Starting {title}"), (now - 13 * 3600 + 60, f"{title} worked")]
    unit = vm.unit("homecloud-restore-test@immich.service")
    unit.takes = 10
    unit.log = [(now - 12 * DAY, "Restoring the newest dump into an empty database"), (now - 12 * DAY + 240, "48213 rows in assets. The backup can be restored")]
    unit = vm.unit("homecloud-update.service")
    unit.takes = 10
    unit.log = [(now - 20 * 3600, "Pulling images"), (now - 20 * 3600 + 200, "Container emby  Running"), (now - 20 * 3600 + 230, "Updated. Every service is healthy")]
    vm.containers = {name: {"state": "running", "health": "healthy" if name in ("immich_server", "emby", "gluetun") else None,
                            "log": [(now - 3600, f"{name} started"), (now - 1200, "listening")]} for name in VM_CONTAINERS}
    vm.containers["immich_s3_sync"]["log"] = [(now - 14 * 3600, "Syncing to s3://immich-backup-us-west-1"), (now - 14 * 3600 + 900, "Completed 412 file(s). The sync worked")]
    vm.containers["papra_backup"]["log"] = [(now - 14 * 3600, "Backing up documents"), (now - 14 * 3600 + 40, "The backup worked")]
