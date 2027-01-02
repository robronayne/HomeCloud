"""Tries the connections between the parts, also those that have to fail. Changes nothing.

Each check is one line below: what it shows, where it runs, the command, and what has to be in the answer.
A command that has to fail says so with "blocked" at the end."""
import concurrent.futures, json, subprocess, sys

HOME, VPN = "198.51.100.7", "203.0.113.50"  # What the simulated ipinfo.io says, see internet/web.py
KUBECTL = ["docker", "compose", "exec", "-T", "control", "kubectl"]


def on(machine, text):
    return ["docker", "compose", "exec", "-T", machine, "/sim/power", "enter", "sh", "-c", text]


def laptop(text):
    return ["docker", "compose", "exec", "-T", "laptop", "sh", "-c", text]


def pod(namespace, deployment, container, text):
    return KUBECTL + ["exec", "-n", namespace, f"deploy/{deployment}", "-c", container, "--", "sh", "-c", text]


def port(address, number):
    """Works on every machine here, and says "blocked" when nothing answers."""
    return f"timeout 6 bash -c '</dev/tcp/{address}/{number}' 2> /dev/null && echo open || echo blocked"


def prometheus(query):
    return ["docker", "compose", "exec", "-T", "control", "sh", "-c",
            f"kubectl get --raw \"/api/v1/namespaces/monitoring/services/prometheus:9090/proxy/api/v1/query?query=$(printf %s '{query}' | jq -sRr @uri)\" | jq -r '.data.result[0].value[1] // \"no answer\"'"]


CHECKS = [
    ("Networks", [
        ("The house cannot reach the VM's network by itself", on("worker1", port("192.168.77.20", 22)), "blocked"),
        ("The VM's only way to the cluster is the tailnet", on("vm", "ip route get 10.43.0.80 | head -1"), "tailscale0"),
    ]),
    ("Tailnet, with the real access policy", [
        ("Your laptop reaches the VM", laptop("nc -w 5 -z 100.86.130.1 9095 && echo open || echo blocked"), "open"),
        ("Your laptop reaches a Pi, through the cluster", laptop("nc -w 5 -z 10.77.0.10 22 && echo open || echo blocked"), "open"),
        ("The VM reaches the web pages of the cluster", on("vm", port("10.43.0.80", 443)), "open"),
        ("The VM may not reach SSH on a Pi", on("vm", port("10.77.0.10", 22)), "blocked"),
        ("The VM may not reach PostgreSQL", on("vm", port("10.77.0.20", 5432)), "blocked"),
        ("The VM finds names of the cluster", on("vm", "getent hosts prometheus.homecloud.internal"), "100.93.219.32"),
        ("The VM trusts the way to a service", on("vm", "curl -sk -m 10 -o /dev/null -w '%{http_code}' https://prometheus.homecloud.internal/-/healthy"), "200"),
        ("A pod reaches the VM, through the Tailscale pod", pod("monitoring", "prometheus", "prometheus", "wget -qO- -T 8 http://vm.networking.svc.cluster.local:9095/"), "Last sign of life"),
    ]),
    ("VPN", [
        ("The house has its own address", on("worker1", "curl -s -m 8 http://ipinfo.io/ip"), HOME),
        ("The cluster leaves through the VPN", pod("vpn", "gluetun", "gluetun", "http_proxy=http://127.0.0.1:8888 wget -qO- -T 8 http://ipinfo.io/ip"), VPN),
        ("The VM has the address of the house", on("vm", "curl -s -m 8 https://ipinfo.io/ip"), HOME),
        ("Downloads leave through the VPN", on("vm", "docker exec qbittorrent curl -s -m 8 https://ipinfo.io/ip"), VPN),
        ("No namespace gets out around it", KUBECTL + ["get", "vpnegress", "-A", "--no-headers"], "Safe"),
    ]),
    ("Heartbeat and logs", [
        ("The VM heard the cluster in the last 11 minutes", on("vm", "f=/var/lib/homecloud/metrics/heartbeat.prom; [ $(( $(date +%s) - $(cut -d' ' -f2 $f) )) -lt 660 ] && echo recent"), "recent"),
        ("Prometheus knows that too", prometheus("time() - homecloud_heartbeat_last_received_timestamp_seconds < bool 660"), "1"),
        # Newer versions of Python are strict about certificates, and curl is not
        ("The VM can warn you through ntfy.sh", on("vm", "python3 -c 'import urllib.request as u; print(u.urlopen(\"https://ntfy.sh/\", timeout=8).status)'"), "200"),
        ("Loki has logs of the VM", pod("monitoring", "prometheus", "prometheus", "wget -qO- -T 8 'http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/label/node/values'"), '"vm"'),
        # It is quiet there, and only new lines are sent. A login is one
        ("The database Pi lets Ansible in", ["docker", "compose", "exec", "-T", "control", "sh", "-c", "ssh -i /login/key -o StrictHostKeyChecking=no "
                                             "-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR pi@10.77.0.20 hostname && sleep 12"], "postgres"),
        ("Loki has logs of the database Pi", pod("monitoring", "prometheus", "prometheus", "wget -qO- -T 8 'http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/label/node/values'"), '"postgres"'),
    ]),
    ("Disks", [
        ("The SSD is mounted on the master", on("master", "findmnt -no FSTYPE,OPTIONS /mnt/ssd"), "ext4 rw"),
        ("The drive is mounted on the database Pi", on("postgres", "findmnt -no FSTYPE,OPTIONS /mnt/postgres_data"), "ext4 rw"),
        ("The media disk is mounted on the VM", on("vm", "findmnt -no FSTYPE,OPTIONS /mnt/media"), "ext4 rw"),
        ("Docker on the VM waits for it", on("vm", "systemctl show docker -p RequiresMountsFor -p Requires"), "mnt-media.mount"),
        ("What the Pis write comes back the same", prometheus("count(homecloud_disk_write_test_success == 0) or vector(0)"), "0"),
    ]),
    ("Metrics", [
        ("Every target that belongs here answers", prometheus('count(up{job!~"cilium|hubble|falco|kyverno|handrail"} == 0) or vector(0)'), "0"),
    ]),
]


def ask(check):
    title, command, wanted = check
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=45)
        answer = (done.stdout.strip() or done.stderr.strip())
    except subprocess.TimeoutExpired:
        answer = "no answer in 45 seconds"
    good = " ".join(wanted.split()) in " ".join(answer.split())
    if title == "No namespace gets out around it":  # All of them, not just one
        lines = [line for line in answer.splitlines() if line.strip()]
        good = bool(lines) and all("Safe" in line for line in lines)
    return good, answer


def main():
    failed = 0
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        for group, checks in CHECKS:
            print(group, flush=True)
            for (title, _, wanted), (good, answer) in zip(checks, pool.map(ask, checks)):
                print(f"  {'ok    ' if good else 'FAILED'}  {title}")
                if not good:
                    failed += 1
                    print(f"          wanted: {wanted}\n          got:    {' '.join(answer.split())[:300]}")
    print(f"\n{failed} failed" if failed else "\nEverything is connected as it should be")
    sys.exit(bool(failed))


if __name__ == "__main__":
    main()
