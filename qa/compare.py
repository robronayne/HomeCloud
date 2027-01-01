"""Compares the simulation with the real cluster, and lists what differs. It only reads, and never looks at a secret.

Real:       Prometheus at its address on the tailnet, and the kubectl of this computer
Simulation: the same questions, asked from inside it"""
import json, subprocess, sys, urllib.parse, urllib.request

REAL = "https://prometheus.homecloud.internal"
# Left out on purpose, see "What Is Left Out" in README.md
LEFT_OUT_JOBS = {"cilium", "hubble", "falco", "kyverno"}
LEFT_OUT = {"glance", "grafana", "portainer", "pihole", "filebrowser", "syncthing", "cilium", "cilium-operator", "metrics-server", "falco"}
LEFT_OUT_NAMESPACES = {"flux-system", "kyverno", "falco", "dns", "apps", "portainer"}
# What differs with the hardware: a Pi has other sensors, disks and network cards than a container
HARDWARE = ("node_hwmon_", "node_thermal_", "node_cooling_", "node_edac_", "node_rapl_", "node_wifi_", "node_mdio_", "node_cpu_", "node_disk_", "node_nvme_",
            "node_softnet_", "node_ethtool_", "node_md_", "node_bonding_", "node_btrfs_", "node_zfs_", "node_xfs_", "node_watchdog_", "node_power_supply_")


def run(*command):
    done = subprocess.run(command, capture_output=True, text=True, timeout=60)
    if done.returncode:
        sys.exit(f"{' '.join(command[:4])}: {done.stderr.strip()[:300]}")
    return done.stdout


def real(path):
    with urllib.request.urlopen(REAL + path, timeout=40) as answer:
        return json.load(answer)["data"]


def simulated(path):
    return json.loads(run("docker", "compose", "exec", "-T", "control", "kubectl", "get", "--raw",
                          "/api/v1/namespaces/monitoring/services/prometheus:9090/proxy" + path))["data"]


def look(ask, kubectl):
    query = lambda text: ask("/api/v1/query?query=" + urllib.parse.quote(text))["result"]
    targets = {}
    for target in ask("/api/v1/targets?state=active")["activeTargets"]:
        targets.setdefault(target["labels"]["job"], []).append(target["health"])
    # Only the names that an alert or a dashboard could use, for each job
    metrics = {}
    for row in query('count by (job, __name__) ({job!=""})'):
        metrics.setdefault(row["metric"]["job"], set()).add(row["metric"]["__name__"])
    rules, alerts = {}, {}
    for group in ask("/api/v1/rules?type=alert")["groups"]:
        for rule in group["rules"]:
            rules[rule["name"]] = (rule["query"], rule["duration"], rule["health"])
            if rule["state"] != "inactive":
                alerts[rule["name"]] = sorted({f'{a["state"]}: {a["annotations"].get("summary", "")}' for a in rule["alerts"]})
    workloads = {}
    for item in json.loads(run(*kubectl, "get", "deployments,daemonsets,statefulsets", "-A", "-o", "json"))["items"]:
        workloads[f'{item["metadata"]["namespace"]}/{item["metadata"]["name"]}'] = [c["image"].removeprefix("docker.io/") for c in item["spec"]["template"]["spec"]["containers"]]
    return {"targets": targets, "metrics": metrics, "rules": rules, "alerts": alerts, "workloads": workloads}


def main():
    a, b = look(real, ["kubectl"]), look(simulated, ["docker", "compose", "exec", "-T", "control", "kubectl"])
    problems = 0

    print("SCRAPE JOBS                 real       simulation   metrics here of those there")
    for job in sorted(set(a["targets"]) | set(b["targets"])):
        up = lambda side: f'{side["targets"].get(job, []).count("up")}/{len(side["targets"].get(job, []))} up'
        there, here = a["metrics"].get(job, set()), b["metrics"].get(job, set())
        missing = sorted(m for m in there - here if not m.startswith(HARDWARE))
        note = f"{len(there & here)} of {len(there)}"
        if job in LEFT_OUT_JOBS and job not in b["targets"]:
            note = "left out"
            missing = []
        print(f"  {job:<25} {up(a):<10} {up(b):<12} {note}")
        if missing:
            problems += len(missing)
            print("      missing: " + ", ".join(missing[:12]) + (f" and {len(missing) - 12} more" if len(missing) > 12 else ""))

    print("\nALERT RULES")
    for name in sorted(set(a["rules"]) | set(b["rules"])):
        x, y = a["rules"].get(name), b["rules"].get(name)
        if not x or not y or x[:2] != y[:2]:
            print(f"  {name}: " + ("only in the simulation" if not x else "only on the real cluster" if not y else "differs"))
    broken = [name for name, rule in b["rules"].items() if rule[2] == "err"]
    print(f'  {len(set(a["rules"]) & set(b["rules"]))} on both sides, {len(broken)} with an error here {broken or ""}')

    print("\nWORKLOADS")
    for name in sorted(set(a["workloads"]) | set(b["workloads"])):
        namespace, short = name.split("/")
        x, y = a["workloads"].get(name), b["workloads"].get(name)
        if y is None and (short in LEFT_OUT or namespace in LEFT_OUT_NAMESPACES or short.startswith("svclb-")):
            continue
        if x is None or y is None:
            if not short.startswith("svclb-"):
                problems += y is None
                print(f"  {name}: " + ("only in the simulation" if x is None else "missing here"))
        elif x != y:
            print(f"  {name}: real {', '.join(x)} / here {', '.join(y)}")
    print(f'  {len(set(a["workloads"]) & set(b["workloads"]))} on both sides')

    for title, side in (("ALERTS NOW, REAL", a), ("ALERTS NOW, SIMULATION", b)):
        print(f"\n{title}")
        for name, what in sorted(side["alerts"].items()):
            print(f"  {name}: {'; '.join(what)[:220]}")
        if not side["alerts"]:
            print("  none")
    print(f"\n{problems} things are on the real cluster, and missing here without a reason")


if __name__ == "__main__":
    main()
