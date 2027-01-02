"""Writes what the other containers need before they start, into the shared volume.

Certificates, keys and tokens are made new on each start, and are good for nothing outside the stack.
The settings come from the charts of the repository, which is mounted at /repo.
"""
import os
import pathlib
import secrets
import shutil
import subprocess

import yaml

from . import exporters

REPO = pathlib.Path(os.environ.get("SIM_REPO", "/repo"))
SHARED = pathlib.Path(os.environ.get("SIM_SHARED", "/shared"))
PUBLIC_URL = os.environ.get("SIM_PUBLIC_URL", "https://localhost:8443")

# Every name under which the simulator answers with TLS
NAMES = ["localhost", "world", "kubernetes.default.svc", "kubernetes.default.svc.cluster.local", "api.github.com", "api.tailscale.com",
         "cluster-secrets.vault.svc.cluster.local", "handrail.homecloud.internal"]

# How long each rule waits in the simulation. Nothing else about a rule is changed
FOR = "15s"


def run(*command):
    subprocess.run(command, check=True, capture_output=True)


def write(path, text, mode=0o644, owner=None):
    path = SHARED / path
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)
    if owner is not None:
        os.chown(path, owner, owner)
    return path


def certificates():
    folder = SHARED / "tls"
    folder.mkdir(parents=True, exist_ok=True)
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=Handrail simulation, not a real authority",
        "-keyout", str(folder / "ca.key"), "-out", str(folder / "ca.crt"),
        "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=world", "-keyout", str(folder / "server.key"), "-out", str(folder / "server.csr"))
    extensions = folder / "server.ext"
    extensions.write_text("subjectAltName=" + ",".join(["IP:127.0.0.1", *[f"DNS:{name}" for name in NAMES]]) +
                          "\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n")
    run("openssl", "x509", "-req", "-in", str(folder / "server.csr"), "-CA", str(folder / "ca.crt"), "-CAkey", str(folder / "ca.key"),
        "-CAcreateserial", "-days", "30", "-extfile", str(extensions), "-out", str(folder / "server.crt"))
    (folder / "ca.key").unlink()
    (folder / "ca.crt").chmod(0o644)
    return str(folder / "server.crt"), str(folder / "server.key")


def ssh(world):
    """The key of Handrail, and one identity that every simulated machine shows."""
    folder = SHARED / "handrail" / "ssh"
    machines = SHARED / "machines"
    for path in (folder, machines):
        shutil.rmtree(path, ignore_errors=True)
        path.mkdir(parents=True)
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "homecloud-handrail", "-f", str(folder / "key"))
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "simulated machine", "-f", str(machines / "host_key"))
    identity = " ".join((machines / "host_key.pub").read_text().split()[:2])
    shutil.copy(folder / "key.pub", machines / "handrail.pub")
    pis = [machine for machine in world.machines.values() if machine.role != "vm"]
    write("handrail/ssh/known_hosts", "".join(f"{machine.address} {identity}\n" for machine in pis))
    vm = world.machines["vm"]
    write("handrail/ssh-vm/known_hosts", f"[{vm.address}]:{vm.port} {identity}\n")
    os.chown(folder / "key", 1000, 1000)
    (folder / "key").chmod(0o600)


def handrail(world):
    values = yaml.safe_load((REPO / "cluster/helm/handrail/values.yaml").read_text())
    config = values["config"]
    # The only setting that differs from the chart
    config["publicUrl"] = PUBLIC_URL
    # And the addresses of the Pis, but only when several stacks run beside each other
    for name, entry in config["machines"].items():
        entry["address"] = world.machines[name].address
    write("handrail/config/handrail.yml", yaml.safe_dump(config, sort_keys=False))
    world.settings["handrail"] = config
    world.kube.token = secrets.token_urlsafe(32)
    write("handrail/serviceaccount/token", world.kube.token)
    write("handrail/serviceaccount/namespace", "monitoring")
    shutil.copy(SHARED / "tls/ca.crt", SHARED / "handrail/serviceaccount/ca.crt")


def shorten(text):
    """The rules as they are, but each waits only a moment before it fires."""
    rules = yaml.safe_load(text)
    for group in rules["groups"]:
        group.pop("interval", None)
        for rule in group["rules"]:
            if "for" in rule:
                rule["for"] = FOR
    return rules


def prometheus(world):
    chart = yaml.safe_load((REPO / "cluster/helm/prometheus/values.yaml").read_text())
    write("prometheus/prometheus.yml", yaml.safe_dump(exporters.scrape_config(world, chart), sort_keys=False))
    rules = shorten((REPO / "cluster/helm/prometheus/files/alerts.yaml").read_text())
    write("prometheus/alerts.yaml", yaml.safe_dump(rules, sort_keys=False, width=1000))
    world.settings["rules"] = [rule for group in rules["groups"] for rule in group["rules"] if "alert" in rule]

    logs = shorten((REPO / "cluster/helm/loki/files/rules.yaml").read_text())
    for group in logs["groups"]:
        group["interval"] = "10s"
    write("loki/rules/fake/rules.yaml", yaml.safe_dump(logs, sort_keys=False, width=1000))
    world.settings["log_rules"] = [rule for group in logs["groups"] for rule in group["rules"]]

    # As templates/alertmanager-config.yaml of the chart, with shorter waiting
    notify = chart["alertmanager"]
    token = world.settings["webhook_token"]
    write("alertmanager/handrail-token", token)
    write("alertmanager/ntfy-token", "tk_" + secrets.token_hex(12))
    write("alertmanager/alertmanager.yml", yaml.safe_dump({
        "route": {"receiver": "phone", "group_by": ["..."], "group_wait": "1s", "group_interval": "5s", "repeat_interval": "72h", "routes": [
            {"matchers": ['alertname="Watchdog"'], "receiver": "heartbeat", "group_interval": "20s", "repeat_interval": "20s"},
            {"receiver": "handrail", "continue": True},
            {"matchers": ['priority="P1"'], "receiver": "phone", "repeat_interval": "1h"},
            {"matchers": ['priority="P2"'], "receiver": "phone", "repeat_interval": "24h"},
            {"receiver": "phone"}]},
        "receivers": [
            {"name": "heartbeat", "webhook_configs": [{"url": notify["heartbeatUrl"], "send_resolved": False}]},
            {"name": "handrail", "webhook_configs": [{"url": notify["handrail"]["url"], "http_config": {"authorization": {"credentials_file": "/shared/alertmanager/handrail-token"}}}]},
            {"name": "phone", "webhook_configs": [{"url": notify["ntfyUrl"], "http_config": {"authorization": {"credentials_file": "/shared/alertmanager/ntfy-token"}}}]}],
    }, sort_keys=False))


def everything(world):
    SHARED.mkdir(parents=True, exist_ok=True)
    (SHARED / "ready").unlink(missing_ok=True)
    tls = certificates()
    ssh(world)
    handrail(world)
    prometheus(world)
    return tls


def ready():
    (SHARED / "ready").write_text("yes\n")
