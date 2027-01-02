"""What can break. A scenario is a list of these on top of the healthy baseline.

Each fault changes the one model, so the metrics, Kubernetes, the logs and the machines all tell the same
story. "since" dates it back ("40m", "2h", "3d"), so that graphs show the moment it broke. Each also says
what repairs it, mostly by leaving the model in a state that the real fix changes back.
"""
import os
import re
import time

import pg8000.native

from . import derived
from .baseline import DAY, NODES, pod_status
from .kube import parse_time, set_condition, stamp

FAULTS = {}


def fault(function):
    FAULTS[function.__name__] = function
    return function


def seconds(text):
    found = re.fullmatch(r"(\d+(?:\.\d+)?)([smhd])", str(text))
    if not found:
        raise ValueError(f"{text!r} is not a time such as 40m")
    return float(found.group(1)) * {"s": 1, "m": 60, "h": 3600, "d": DAY}[found.group(2)]


def ago(text):
    return time.time() - seconds(text)


def apply(world, entry):
    """entry is {name: {parameters}}, or only a name."""
    name, parameters = (entry, {}) if isinstance(entry, str) else next(iter(entry.items()))
    if name not in FAULTS:
        raise ValueError(f"There is no fault {name}. There are: {', '.join(sorted(FAULTS))}")
    parameters = dict(parameters or {})
    since = ago(parameters.pop("since")) if "since" in parameters else None
    world.emit("fault", name=name, parameters=parameters)
    FAULTS[name](world, since=since, **parameters)
    derived.sync(world, since=since)


def when(world, kind, action, once=True, **match):
    """Does something as soon as an event of the simulator matches. This is how a repair has its effect."""
    state = {"done": False}

    def listener(event):
        if state["done"] or event["kind"] != kind or any(event.get(key) != value for key, value in match.items()):
            return
        state["done"] = once
        action()
    world.on(listener)


def wire(world):
    """What always follows from something, whatever the scenario is."""
    def device(event):
        if event["kind"] == "device_changed":
            tailnet = world.target("tailscale")
            for metric in ("tailnet_device_online", "tailnet_device_direct"):
                for series in tailnet.find(metric, address=event["address"]):
                    series.set(None if event["removed"] else 0)
    world.on(device)


def past_logs(world):
    """A little of what a quiet day looks like in the logs."""
    now = time.time()
    logs = world.logs
    for back in range(0, 6 * 3600, 600):
        at = now - back
        logs.write({"service": "alertmanager", "namespace": "monitoring", "node": "worker2"}, 'level=info component=dispatcher msg="Notify success" receiver=heartbeat', at)
        logs.write({"service": "homecloud-heartbeat", "node": "vm", "job": "journal"}, "Heard the cluster", at - 7)
        logs.write({"service": "homecloud-operator", "namespace": "homecloud", "node": "worker3"}, 'level=info msg="Reconciled" kind=VolumeBudget', at - 30)
        logs.access("100.76.204.83", "grafana.homecloud.internal", "GET", "/api/dashboards/home", 200, at - 50)
        logs.write({"service": "loki", "namespace": "monitoring", "node": "worker2"}, 'level=info component=compactor msg="applied retention"', at - 90)
    for machine in world.machines.values():
        for at, text in machine.kernel:
            logs.write({"service": "kernel", "node": machine.name, "job": "journal"}, text, at)
    logs.write({"service": "ssh", "node": "master", "job": "journal"}, "Accepted publickey for rob from 100.101.17.4 port 51234 ssh2: ED25519", now - 2 * 3600)
    logs.write({"service": "patching", "namespace": "argo", "node": "worker2"}, "Everything is patched", world.facts["patching_last"] + 3600)


# ----------------------------------------------------------------------------------------------------------------------
# Pis
# ----------------------------------------------------------------------------------------------------------------------
@fault
def node_cordoned(world, node, since=None):
    """Kubernetes starts nothing new on it."""
    def work(found):
        found.setdefault("spec", {})["unschedulable"] = True
        found["spec"]["taints"] = [{"key": "node.kubernetes.io/unschedulable", "effect": "NoSchedule", "timeAdded": stamp(since)}]
    world.kube.change("nodes", node, None, work)


@fault
def kubelet_stopped(world, node, since=None, heals="restart", says=None):
    """k3s on it is not running. Linux is fine."""
    machine = world.machines[node]
    service = "k3s.service" if machine.role == "master" else "k3s-agent.service"
    at = since or time.time()
    unit = machine.unit(service)
    unit.active, unit.result = "failed", "exit-code"
    lines = says or ['level=error msg="Failed to connect to proxy" error="dial tcp 10.77.0.10:6443: i/o timeout"',
                     'level=fatal msg="kubelet exited: failed to run Kubelet: context deadline exceeded"',
                     f"{service}: Main process exited, code=exited, status=1/FAILURE", f"{service}: Failed with result 'exit-code'."]
    unit.log += [(at + index, line) for index, line in enumerate(lines)]
    machine.facts["kubernetes_broken"] = {"heals": heals, "says": lines[:2]}
    for index, line in enumerate(lines):
        world.logs.write({"service": service.removesuffix(".service"), "node": node, "job": "journal"}, line, at + index)
    world.controller.set_node(node, False, since=at)


@fault
def machine_off(world, machine, since=None, hangs=False, cable=False):
    """No power. With hangs, it has power and network but Linux does not answer. With cable, only the network is gone."""
    found = world.machines[machine]
    at = since or time.time()
    (found.linux if hangs else found.network if cable else found.power).set(0, since=at)
    # What did not run meanwhile is still missing when it is on again
    for metric in ("homecloud_backup_last_run_timestamp_seconds", "homecloud_backup_last_success_timestamp_seconds"):
        for series in world.node(machine).find(metric):
            series.set(series.at(at), since=at)
    if machine in NODES:
        world.controller.set_node(machine, False, since=at + 40)


@fault
def exporter_stopped(world, machine, since=None):
    """Linux works, but nothing reports. A restart of node_exporter or of the Pi brings it back."""
    target = world.node(machine)
    target.reachable.set(0, since=since)
    world.machines[machine].facts.setdefault("on_boot", []).append(lambda: target.reachable.set(1))
    when(world, "unit_done", lambda: target.reachable.set(1), machine=machine, unit="node_exporter.service")


@fault
def weak_power(world, machine, since=None):
    """The power supply dips, as with a phone charger."""
    at = since or time.time()
    series = world.node(machine).one("node_hwmon_in_lcrit_alarm_volts")
    series.set(lambda moment: 1 if int(moment // 240) % 3 == 0 else 0, since=at)
    world.machines[machine].facts["throttled"] = "0x50005"
    world.logs.kernel(world.machines[machine], "hwmon hwmon1: Undervoltage detected!", at + 5)


@fault
def kernel_says(world, machine, lines, since=None, every="30s"):
    """Linux on it writes these lines."""
    at = since or time.time()
    for index, line in enumerate(lines):
        world.logs.kernel(world.machines[machine], line, at + index * seconds(every))


@fault
def cut(world, what, since=None):
    """Something Handrail asks does not answer: prometheus, loki, alertmanager, kubernetes, database, github, vault, handrail-metrics."""
    world.cut.add(what)
    if what == "kubernetes":
        world.kube.down = True


@fault
def mend(world, what, since=None):
    world.cut.discard(what)
    if what == "kubernetes":
        world.kube.down = False


@fault
def no_ssh(world, machine, since=None):
    """Linux works, but does not let Handrail in."""
    world.machines[machine].facts["no_ssh"] = True


@fault
def hot(world, machine, celsius, busy=False, since=None):
    """Too warm. With busy, because all of its processors work."""
    target = world.node(machine)
    target.one("node_thermal_zone_temp").set(celsius, since=since)
    if busy:
        for series in target.find("node_cpu_seconds_total"):
            series.set({"idle": 0.03, "user": 0.85, "system": 0.12}[series.labels["mode"]], since=since)
        world.machines[machine].facts["load"] = "7.91, 7.44, 6.02"


# ----------------------------------------------------------------------------------------------------------------------
# What a person does, in place of a button
# ----------------------------------------------------------------------------------------------------------------------
@fault
def plug_in(world, machine, since=None):
    """Someone gives it power and network again."""
    world.commands.boot(world.machines[machine])


# ----------------------------------------------------------------------------------------------------------------------
# Patching
# ----------------------------------------------------------------------------------------------------------------------
@fault
def patching_run(world, since=None, phase="Failed", at_step="worker2", says=None, scheduled=True):
    """A run of the monthly patching that stopped at one step, or is still at it."""
    started = since or time.time()
    steps = world.facts["patching_steps"]
    name = "patching-" + str(int(started))[-10:]
    nodes = {}
    for index, step in enumerate(steps):
        done = steps.index(at_step) > index
        if not done and step != at_step:
            break
        nodes[f"{name}-{index}"] = {"id": f"{name}-{index}", "displayName": step, "type": "Pod", "templateName": "machine", "startedAt": stamp(started + index * 300),
                                    "phase": "Succeeded" if done else phase if phase != "Running" else "Running"}
    reason = says or "Everything is patched" if phase == "Succeeded" else says or f"Gave up after 15 minutes: Kubernetes on {at_step} did not come back"
    status = {"phase": phase, "startedAt": stamp(started), "progress": f"{steps.index(at_step)}/{len(steps)}", "nodes": nodes}
    if phase != "Running":
        status.update(finishedAt=stamp(started + steps.index(at_step) * 300 + 900), message=reason)
    world.kube.put("workflows", {"metadata": {"namespace": "argo", "name": name, "creationTimestamp": stamp(started),
                                              "labels": {"workflows.argoproj.io/cron-workflow": "patching"}},
                                 "spec": world.facts["patching_spec"], "status": status}, at=started)
    for index, step in enumerate(steps[:steps.index(at_step) + 1]):
        world.logs.write({"service": "patching", "namespace": "argo", "node": "worker2"}, f"{step}: patching", started + index * 300)
    if phase != "Running":
        world.logs.write({"service": "patching", "namespace": "argo", "node": "worker2"}, reason, started + steps.index(at_step) * 300 + 900)
        if scheduled:
            world.kube.change("cronworkflows", "patching", "argo", lambda found: found["status"].update(failed=found["status"].get("failed", 0) + 1, lastScheduledTime=stamp(started)))
        world.controller.broken.pop(("patching",), None)


@fault
def patch_failed(world, machine, says, since=None):
    """The updates of one machine failed. The next try works."""
    at = since or time.time()
    found = world.machines[machine]
    unit = found.unit("homecloud-patch.service" if machine == "vm" else "homecloud-patch-run.service")
    unit.active, unit.result = "failed", "exit-code"
    unit.log += [(at + index, line) for index, line in enumerate(says)]
    world.node(machine).one("homecloud_patch_success").set(0, since=at)


@fault
def last_patched(world, machine, ago, since=None):
    """Its updates worked the last time, and that is too long ago."""
    then = time.time() - seconds(ago)
    world.node(machine).one("homecloud_patch_last_success_timestamp_seconds").set(then, since=float("-inf"))


# ----------------------------------------------------------------------------------------------------------------------
# Disks
# ----------------------------------------------------------------------------------------------------------------------
def disk_says(world, machine, kind, lines, at):
    world.machines[machine].unit(f"homecloud-disk-check@{kind}.service").log += [(at + index, line) for index, line in enumerate(lines)]


@fault
def disk_read_only(world, machine, mount="/", since=None):
    """Linux stopped writing to it after an error."""
    at = since or time.time()
    target = world.node(machine)
    target.one("node_filesystem_readonly", mountpoint=mount).set(1, since=at)
    device = target.one("node_filesystem_readonly", mountpoint=mount).labels["device"].removeprefix("/dev/")
    world.logs.kernel(world.machines[machine], f"EXT4-fs error (device {device}): ext4_journal_check_start:84: Detected aborted journal", at)
    world.logs.kernel(world.machines[machine], f"EXT4-fs ({device}): Remounting filesystem read-only", at + 1)
    write_test_failed(world, machine, mount, "[Errno 30] Read-only file system", since=at)


@fault
def write_test_failed(world, machine, mount="/", problem="it gave back something other than what was written", since=None):
    """The test every 15 minutes finds it. So does each one from now on."""
    at = since or time.time()
    line = f"ERROR The write test on {mount} failed: {problem}"
    world.node(machine).one("homecloud_disk_write_test_success", mount=mount).set(0, since=at)
    world.machines[machine].facts.setdefault("write_test_says", []).append(line)
    disk_says(world, machine, "write", [line], at)


@fault
def filesystem_errors(world, machine, mount="/", count=3, since=None):
    """Linux counted errors. The count stays, whatever is checked."""
    at = since or time.time()
    line = f"ERROR Linux counted {count} errors in the file system on {mount}"
    world.node(machine).one("homecloud_disk_filesystem_errors", mount=mount).set(count, since=at)
    world.machines[machine].facts.setdefault("write_test_says", []).append(line)
    disk_says(world, machine, "write", [line], at)


@fault
def bad_sectors(world, machine, disk="sda", count=8, since=None):
    """The drive replaced some of its sectors. It says so in its own numbers, and nothing writes a line."""
    world.node(machine).one("homecloud_disk_smart_bad_sectors", disk=disk).set(count, since=since)


@fault
def drive_unhealthy(world, machine, disk="sda", since=None):
    """The drive says that it will fail."""
    world.node(machine).one("homecloud_disk_smart_healthy", disk=disk).set(0, since=since)


@fault
def files_damaged(world, machine, files, since=None):
    """Files changed although nobody wrote to them. files: [{kind, path, package}]. Installing the package again repairs one."""
    at = since or time.time()
    found = world.machines[machine]
    found.facts["damaged"] = [(entry["kind"], entry["path"]) for entry in files]
    found.facts["packages"].update({entry["path"]: entry["package"] for entry in files if entry.get("package")})
    for kind in {entry["kind"] for entry in files}:
        world.node(machine).one("homecloud_disk_damaged_files", kind=kind).set(sum(entry["kind"] == kind for entry in files), since=at)
    world.node(machine).one("homecloud_disk_files_last_run_timestamp_seconds").set(at, since=at)
    disk_says(world, machine, "files", [f"ERROR Damaged ({entry['kind']}): {entry['path']}" for entry in files], at)

    def repaired(packages):
        found.facts["damaged"] = [(kind, path) for kind, path in found.facts["damaged"] if found.facts["packages"].get(path) not in packages]
    found.facts["on_repair"] = repaired


@fault
def disk_not_checked(world, machine, kind, ago, since=None):
    """The timer of one of the checks does not run any more."""
    then = time.time() - seconds(ago)
    metric = "homecloud_disk_write_test_last_run_timestamp_seconds" if kind == "write" else f"homecloud_disk_{kind}_last_run_timestamp_seconds"
    world.node(machine).one(metric).set(then, since=then)
    unit = world.machines[machine].unit(f"homecloud-disk-check@{kind}.service")
    unit.log = [(then, f"INFO Checked {kind}: nothing wrong")]


@fault
def ssd_missing(world, how="unmounted", since=None):
    """The drive of the master is gone, and Kubernetes with it. how: unmounted, renamed (only a restart finds it) or dead."""
    at = since or time.time()
    master, target = world.machines["master"], world.node("master")
    master.facts["ssd"] = "unmounted"
    if how != "unmounted":
        master.facts["ssd_dead" if how == "dead" else "ssd_gone"] = True
    unit = master.unit("k3s.service")
    unit.active, unit.result = "failed", "exit-code"
    unit.log.append((at + 2, "k3s.service: Failed with result 'exit-code'."))
    disk_says(world, "master", "write", ["ERROR /mnt/ssd is in fstab, but not mounted"], at + 30)
    gone = [series for series in target.series.values() if series.labels.get("mountpoint") == "/mnt/ssd"
            or (series.labels.get("mount") == "/mnt/ssd" and series.name != "homecloud_disk_mounted")
            or (how != "unmounted" and series.labels.get("device") == "sda")]
    before = [(series, series.last()) for series in gone]
    for series in gone:
        series.set(None, since=at)
    target.one("homecloud_disk_mounted", mount="/mnt/ssd").set(0, since=at)

    def back():
        for series, value in before:
            series.set(value)
        target.one("homecloud_disk_mounted", mount="/mnt/ssd").set(1)
    # The check that writes the metric runs every 15 minutes. Here it comes a moment later
    when(world, "ssd", lambda: world.later(5, back, "the next check of the disks"), machine="master", state="mounted")


@fault
def disk_full(world, machine, mount="/", percent=91, frees=None, since=None):
    """frees: what makes room again, "clean-images" or "update"."""
    target = world.node(machine)
    free, size = target.one("node_filesystem_avail_bytes", mountpoint=mount), target.one("node_filesystem_size_bytes", mountpoint=mount).now()
    before = free.last()
    free.set(size * (1 - percent / 100), since=since)
    empty = lambda: free.set(before)  # noqa: E731
    if frees == "clean-images":
        world.machines[machine].facts["unused_images"] = ["docker.io/library/postgres:15", "ghcr.io/immich-app/immich-server:v1.99.0", "docker.io/grafana/grafana:10.4.1"]
        world.machines[machine].facts["on_clean_images"] = empty
    elif frees == "update":
        when(world, "unit_done", empty, machine=machine, unit="homecloud-update.service")


@fault
def kubelet_stopped_by_full_disk(world, node, since=None):
    """Kubernetes stopped because the card is full, and systemd starts it again once there is room."""
    disk_full(world, node, percent=98, frees="clean-images", since=since)
    kubelet_stopped(world, node, since=since, heals="space", says=['level=fatal msg="failed to write: no space left on device"'])
    machine = world.machines[node]
    make_room = machine.facts["on_clean_images"]

    def room():
        make_room()
        machine.facts.pop("kubernetes_broken", None)
        world.later(3, lambda: world.commands.start(machine, "k3s-agent.service", wait=False), "systemd starts k3s again")
    machine.facts["on_clean_images"] = room


# ----------------------------------------------------------------------------------------------------------------------
# Backups, restore tests and the VM
# ----------------------------------------------------------------------------------------------------------------------
@fault
def backup_failed(world, machine, job, says, since=None):
    """The last backup of a Pi or the VM failed. The next one works."""
    at = since or time.time()
    unit = world.machines[machine].unit(f"homecloud-backup@{job}.service")
    unit.active, unit.result = "failed", "exit-code"
    unit.log += [(at + index, line) for index, line in enumerate([f"Starting {unit.title}", *says])]
    target = world.node(machine)
    target.one("homecloud_backup_success", backup=unit.title).set(0, since=at)
    last = target.one("homecloud_backup_last_success_timestamp_seconds", backup=unit.title)
    last.set(last.at(at - 60), since=at - 60)


@fault
def backup_old(world, machine, title, ago, since=None):
    """The last backup worked, and that is too long ago. Nothing failed, because nothing ran."""
    then = time.time() - seconds(ago)
    for metric in ("homecloud_backup_last_run_timestamp_seconds", "homecloud_backup_last_success_timestamp_seconds"):
        world.node(machine).one(metric, backup=title).set(then, since=then)


@fault
def passwords_backup_failed(world, says, since=None):
    """The backup of Vaultwarden failed last night. The next one works."""
    kube = world.kube
    newest = max(kube.list("jobs", "vault"), key=lambda job: job["status"]["startTime"])
    started = parse_time(newest["status"]["startTime"])

    def failed(job):
        job["status"] = {"startTime": stamp(started), "failed": 2}
        set_condition(job, "Failed", "True", "BackoffLimitExceeded", "Job has reached the specified backoff limit", at=started + 120)
    kube.change("jobs", newest["metadata"]["name"], "vault", failed)
    kube.change("cronjobs", "vaultwarden-backup", "vault", lambda cron: cron["status"].update(lastSuccessfulTime=stamp(started - DAY + 95)))
    for index, line in enumerate(says):
        world.logs.write({"namespace": "vault", "service": "vaultwarden-backup", "node": "worker1"}, line, started + 10 + index)


@fault
def photos_backup_failed(world, says, since=None):
    """The container that sends the photos to AWS failed. It tries again when it starts."""
    at = since or time.time()
    container = world.machines["vm"].containers["immich_s3_sync"]
    container["log"] += [(at + index, line) for index, line in enumerate(says)]
    failed = [series for series in world.node("vm").find("homecloud_backup_success") if series.labels["backup"].startswith("Immich upload")]
    for series in failed:
        series.set(0, since=at)

    def again():
        now = time.time()
        container["log"].append((now, "Completed 412 file(s). The sync worked"))
        for series in failed:
            series.set(1)
            world.node("vm").one("homecloud_backup_last_success_timestamp_seconds", backup=series.labels["backup"]).set(now)
    when(world, "container_restarted", lambda: world.later(4, again, "the photos are sent again"), container="immich_s3_sync")


@fault
def restore_test_failed(world, says, since=None):
    """The last restore test failed. The next one works."""
    at = since or time.time()
    unit = world.machines["vm"].unit("homecloud-restore-test@immich.service")
    unit.active, unit.result = "failed", "exit-code"
    unit.log += [(at + index, line) for index, line in enumerate(says)]
    world.node("vm").one("homecloud_restore_test_success").set(0, since=at)


@fault
def restore_test_old(world, ago, since=None):
    """It worked the last time, and that is too long ago."""
    then = time.time() - seconds(ago)
    for metric in ("homecloud_restore_test_last_run_timestamp_seconds", "homecloud_restore_test_last_success_timestamp_seconds"):
        world.node("vm").one(metric).set(then, since=float("-inf"))
    world.machines["vm"].unit("homecloud-restore-test@immich.service").log = []


@fault
def update_failed(world, says, since=None):
    """The nightly update of the VM failed. The next one works."""
    at = since or time.time()
    unit = world.machines["vm"].unit("homecloud-update.service")
    unit.active, unit.result = "failed", "exit-code"
    unit.log += [(at + index, line) for index, line in enumerate(says)]
    world.node("vm").one("homecloud_update_success").set(0, since=at)


@fault
def heartbeat_not_heard(world, since=None):
    """The VM is on, and what listens for the heartbeat is not running. An update starts it again."""
    at = since or time.time()
    series = world.node("vm").one("homecloud_heartbeat_last_received_timestamp_seconds")
    before = series.last()
    series.set(series.at(at), since=at)
    world.cut.add("heartbeat")
    with world.lock:
        world.logs.waiting = [entry for entry in world.logs.waiting if entry[0]["service"] != "homecloud-heartbeat" or entry[1] < at]
    world.logs.write({"service": "homecloud-heartbeat", "node": "vm", "job": "journal"}, "homecloud-heartbeat.service: Main process exited, code=killed, status=9/KILL", at)
    for back in range(int(max(0, time.time() - at) // 600)):
        world.logs.write({"service": "alertmanager", "namespace": "monitoring", "node": "worker2"},
                         'level=warn component=dispatcher receiver=heartbeat msg="Notify attempt failed, will retry later" err="connect: connection refused"', at + 600 * back)

    def heard():
        world.cut.discard("heartbeat")
        series.set(time.time())
        world.later(60, lambda: series.set(before), "the next heartbeats")
    when(world, "unit_done", heard, machine="vm", unit="homecloud-update.service")


# ----------------------------------------------------------------------------------------------------------------------
# Services in Kubernetes
# ----------------------------------------------------------------------------------------------------------------------
@fault
def deployment_crashing(world, namespace, name, heals="restart", says=None, since=None):
    """Its pod starts and stops again and again. heals: restart, deploy, or None for nothing from here."""
    at = since or time.time()
    world.controller.break_deployment(namespace, name, heals=heals, since=at)
    for index, line in enumerate(says or []):
        world.logs.write({"service": name, "namespace": namespace, "node": "worker2"}, line, at + index)
    if heals == "deploy":
        def repair():
            world.kube.change("deployments", name, namespace, lambda found: found["spec"]["template"]["metadata"].setdefault("annotations", {}).update(deployed=stamp()))
        world.controller.broken[("deployment", namespace, name)]["repair"] = repair


@fault
def pod_missing(world, namespace, name, node, reason="CrashLoopBackOff", since=None):
    """The pod of a daemon set on one Pi does not start."""
    for pod in world.controller.pods_of(namespace, name):
        if pod["spec"]["nodeName"] == node:
            pod["status"] = pod_status(node, name, since or time.time(), False, restarts=11, waiting=reason)
            world.kube.put("pods", pod)
    world.controller.recount()


@fault
def release_failed(world, name, says="Helm upgrade failed: context deadline exceeded", since=None):
    """Flux could not deploy a chart. Trying again works."""
    def work(release, works=False, at=since):
        set_condition(release, "Ready", "True" if works else "False", "UpgradeSucceeded" if works else "UpgradeFailed", "Helm upgrade succeeded" if works else says, at=at)
    world.kube.change("helmreleases", name, "flux-system", work)
    world.controller.broken[("release", name)] = {
        "heals": "deploy", "repair": lambda: world.kube.change("helmreleases", name, "flux-system", lambda release: work(release, True, None))}


@fault
def service_incomplete(world, namespace, name, part="Check", says="Uptime Kuma did not answer", heals="deploy", since=None):
    """The operator could not make one part of a HomeService. heals: deploy, or kuma when that has to run first."""
    def work(service, works=False, at=since):
        for kind in (part, "Ready"):
            set_condition(service, kind, "True" if works else "False", "Created" if works else "Failed", "It is there" if works else says, at=at)
    world.kube.change("homeservices", name, namespace, work)
    world.logs.write({"service": "homecloud-operator", "namespace": "homecloud", "node": "worker3"}, f'level=error msg="{says}" kind=HomeService name={name} namespace={namespace}', since)

    def repair():
        world.kube.change("homeservices", name, namespace, lambda service: work(service, True, None))
    if heals == "deploy":
        world.controller.broken[("homeservice", namespace, name)] = {"heals": "deploy", "repair": repair}
    else:
        when(world, "deployment_started", lambda: world.later(3, repair, "the operator tries again"), namespace="monitoring", name="uptime-kuma", works=True)


@fault
def falco_saw(world, node, rule, priority=4, says=None, since=None):
    """A program did what programs in a container normally do not do."""
    at = since or time.time()
    counter = world.target("falco", node).counter("falcosecurity_falco_rules_matches_total", None, rule_name=rule, priority=str(priority), source="syscall", tag_container="true")
    counter.changes = [(float("-inf"), None), (at, 1), (at + 3, 0)]
    for index, line in enumerate(says or [rule]):
        world.logs.write({"service": "falco", "namespace": "falco", "node": node}, line, at + index)


# ----------------------------------------------------------------------------------------------------------------------
# Volumes and logs
# ----------------------------------------------------------------------------------------------------------------------
def budget(world, namespace, claim, since, **status):
    world.kube.change("volumebudgets", claim, namespace, lambda found: found["status"].update(status))


@fault
def volume_grew(world, namespace, claim, percent=130, since=None):
    """More than its soft limit, after a sudden jump. A restart cleans it up."""
    found = world.kube.get("volumebudgets", claim, namespace)
    before, limit = found["status"]["used"], derived.quantity(found["spec"]["softLimit"])
    budget(world, namespace, claim, since, used=str(int(limit * percent / 100)), phase="OverSoftLimit")
    when(world, "deployment_started", lambda: world.later(3, lambda: budget(world, namespace, claim, None, used=before, phase="Within"), "it is measured again"),
         namespace=namespace, name=claim, works=True)


@fault
def volume_stopped(world, namespace, claim, since=None):
    """Over its hard limit, so the operator stopped what writes to it."""
    limit = derived.quantity(world.kube.get("volumebudgets", claim, namespace)["spec"]["hardLimit"])
    budget(world, namespace, claim, since, used=str(int(limit * 1.02)), phase="Stopped", stopped=[f"Deployment/{claim}"])
    world.kube.change("deployments", claim, namespace, lambda found: found["spec"].update(replicas=0))
    world.controller.roll(namespace, claim, False)


@fault
def raise_limit(world, namespace, claim, since=None):
    """Someone raised the limits in the chart, and the operator starts the service again."""
    world.kube.change("volumebudgets", claim, namespace, lambda found: (found["spec"].update(softLimit="20Gi", hardLimit="25Gi"), found["status"].pop("stopped", None), found["status"].update(phase="Within")))
    world.kube.change("deployments", claim, namespace, lambda found: found["spec"].update(replicas=1))


@fault
def volume_not_measured(world, namespace, claim, says="No pod could look at it: the folder is not there on worker3", since=None):
    world.kube.change("volumebudgets", claim, namespace, lambda found: set_condition(found, "Measured", "False", "Failed", says, at=since))


@fault
def measure_again(world, namespace, claim, since=None):
    """Whatever kept the operator from looking is repaired."""
    world.kube.change("volumebudgets", claim, namespace, lambda found: set_condition(found, "Measured", "True", "Measured", "Measured again"))


@fault
def log_flood(world, service, namespace, since=None):
    """One service writes far more than all of the others together."""
    at = since or time.time()
    loki = world.target("loki")
    loki.one("loki_distributor_bytes_received_total").set(90_000, since=at)
    line = f"level=debug msg=\"{service} asks again\" " + "x" * 900
    now = time.time()
    for index in range(1500):
        world.logs.write({"service": service, "namespace": namespace, "node": "worker3"}, f"{index} {line}", at + (now - at) * index / 1500)


@fault
def old_logs_stay(world, ago, since=None):
    """Loki's compactor hangs, until Loki is restarted."""
    then = time.time() - seconds(ago)
    series = world.target("loki").one("loki_compactor_apply_retention_last_successful_run_timestamp_seconds")
    before = series.last()
    series.set(then, since=then)
    world.logs.write({"service": "loki", "namespace": "monitoring", "node": "worker2"}, 'level=error component=compactor msg="failed to apply retention" err="context canceled"', time.time() - 1200)
    when(world, "deployment_started", lambda: series.set(before), namespace="monitoring", name="loki", works=True)


# ----------------------------------------------------------------------------------------------------------------------
# Keys and certificates
# ----------------------------------------------------------------------------------------------------------------------
@fault
def certificate_old(world, namespace, name, days, says=None, since=None):
    """It should have renewed itself 30 days before its end."""
    now = time.time()

    def work(found):
        found["status"].update(notBefore=stamp(now - (90 - days) * DAY), notAfter=stamp(now + days * DAY), renewalTime=stamp(now - (30 - days) * DAY))
    world.kube.change("certificates", name, namespace, work)
    target = world.target("cert-manager")
    derived.sync(world, since=float("-inf"))
    assert target.find("certmanager_certificate_expiration_timestamp_seconds", name=name)
    for back, line in enumerate(says or []):
        world.logs.write({"service": "cert-manager", "namespace": "cert-manager", "node": "worker2"}, line, now - 1800 * (back + 1))


@fault
def renew_certificate(world, namespace, name, since=None):
    """Someone repaired what kept it from renewing."""
    now = time.time()
    world.kube.change("certificates", name, namespace, lambda found: found["status"].update(notBefore=stamp(now), notAfter=stamp(now + 90 * DAY), renewalTime=stamp(now + 60 * DAY)))


@fault
def credential_expires(world, namespace, name, days, since=None):
    """It ends soon, so its reminder has begun."""
    now = time.time()
    world.kube.change("expiringcredentials", name, namespace, lambda found: found["status"].update(changedAt=stamp(now - 350 * DAY), expiresAt=stamp(now + days * DAY)))


@fault
def credential_undated(world, namespace, name, since=None):
    """The operator does not know its date, until the secret is loaded again."""
    before = world.kube.get("expiringcredentials", name, namespace)["status"]["expiresAt"]

    def lost(found):
        found["status"].pop("expiresAt", None)
        set_condition(found, "ExpiryKnown", "False", "NoDate", "The item in Vaultwarden does not say when it was changed", at=since)

    def known(found):
        found["status"]["expiresAt"] = before
        set_condition(found, "ExpiryKnown", "True", "Known", f"Expires on {before[:10]}")
    world.kube.change("expiringcredentials", name, namespace, lost)
    when(world, "secret_synced", lambda: world.kube.change("expiringcredentials", name, namespace, known), namespace=namespace, name=name)


@fault
def secret_failed(world, namespace, name, since=None):
    """It could not be loaded from Vaultwarden, and is not tried again."""
    world.controller.broken[("secret", namespace, name)] = {"reason": "could not find the item", "heals": "sync"}
    world.kube.change("externalsecrets", name, namespace, lambda found: set_condition(found, "Ready", "False", "SecretSyncedError", "could not find the item", at=since))


@fault
def credential_rejected(world, namespace, name, since=None):
    """It was replaced, and the check afterwards failed."""
    at = since or time.time()
    world.kube.change("expiringcredentials", name, namespace, lambda found: found["status"].update(verified="Failed", changedAt=stamp(at - 90), verifiedAt=stamp(at)))
    world.logs.write({"service": "gluetun", "namespace": "vpn", "node": "worker2"}, "ERROR [wireguard] handshake did not complete after 5 seconds", at)


@fault
def next_key_fails(world, namespace, name, since=None):
    """Whatever is pasted next does not work."""
    world.controller.broken[("credential", namespace, name)] = {"reason": "the handshake did not complete"}


# ----------------------------------------------------------------------------------------------------------------------
# The VPN
# ----------------------------------------------------------------------------------------------------------------------
@fault
def vpn_leak(world, namespace, pods=2, since=None):
    """Test pods got to the internet with the address of the home."""
    at = since or time.time()
    world.controller.leaking[namespace] = {"pods": pods}

    def work(egress):
        egress["status"].update(result="Leak", leaks=pods, tested="6 pods tried", testedAt=stamp(at), answeredAt=stamp(at))
        set_condition(egress, "Tested", "False", "Leak", "Test pods reached the internet with the address of your home connection", at=at)
    world.kube.change("vpnegresses", "vpn", namespace, work)
    world.logs.write({"service": "vpn-test", "namespace": namespace, "node": "worker2"}, f"Leak: {pods} of 6 pods got out with 203.0.113.7", at)


@fault
def vpn_leak_fixed(world, namespace, since=None):
    """Someone repaired Cilium."""
    world.controller.leaking.pop(namespace, None)


@fault
def lockdown_missing(world, namespace, since=None):
    """The network policy that locks the pods in is gone. Flux brings it back."""
    world.kube.change("vpnegresses", "vpn", namespace, lambda egress: set_condition(egress, "LockedDown", "False", "PolicyMissing", "The network policy is not there", at=since))


@fault
def lockdown_restored(world, namespace, since=None):
    world.kube.change("vpnegresses", "vpn", namespace, lambda egress: set_condition(egress, "LockedDown", "True", "PolicyInPlace", "The network policy is in place"))


@fault
def vpn_not_tested(world, namespace, ago, since=None):
    """The tests gave no answer for a long time. The next one does."""
    def work(egress):
        egress["status"].update(result="Inconclusive", leaks=0, tested="6 pods tried, but the VPN gave no answer either", testedAt=stamp(time.time() - 1500), answeredAt=stamp(time.time() - seconds(ago)))
        set_condition(egress, "Tested", "False", "Inconclusive", "The internet or the VPN is down, so the test proves nothing")
    world.kube.change("vpnegresses", "vpn", namespace, work)


# ----------------------------------------------------------------------------------------------------------------------
# Logins
# ----------------------------------------------------------------------------------------------------------------------
LOGIN_PATHS = {"grafana": "/login", "pihole": "/api/auth", "vaultwarden": "/identity/connect/token"}


@fault
def wrong_passwords(world, ip, page, count=7, worked=False, since=None):
    """Somebody tries passwords, every few seconds until now. With worked, the last one was right."""
    now = time.time()
    path, host = LOGIN_PATHS[page], f"{page}.homecloud.internal"
    for index in range(count):
        world.logs.access(ip, host, "POST", path, 401, now - 12 - 9 * (count - index))
    if worked:
        world.logs.access(ip, host, "POST", path, 200, now - 6)
        world.logs.access(ip, host, "GET", "/api/dashboards/home", 200, now - 4)
    for series in world.target("traefik").find("traefik_service_requests_total", code="401"):
        if page in series.labels["service"]:
            series.set(count / 90, since=now - 90)
            world.later(5, lambda series=series: series.set(0.0004), "the tries end")


@fault
def device_offline(world, name, since=None):
    for device in world.devices:
        if device["hostname"] == name:
            device["online"] = False
            for metric in ("tailnet_device_online", "tailnet_device_direct"):
                world.target("tailscale").one(metric, device=name).set(0, since=since)


# ----------------------------------------------------------------------------------------------------------------------
# For the History page
# ----------------------------------------------------------------------------------------------------------------------
@fault
def pipelines_ran(world, since=None):
    """What GitHub says about the repository, in the few fields that are read."""
    def run(number, name, hours, conclusion):
        at = stamp(time.time() - hours * 3600)
        return {"id": number, "name": name, "run_number": number, "event": "push", "status": "completed", "conclusion": conclusion, "created_at": at, "updated_at": at,
                "html_url": f"{base}/actions/runs/{number}"}
    base = world.settings["handrail"]["repositoryUrl"]
    repo = "/repos" + base.removeprefix("https://github.com").removesuffix(".git")
    world.facts["github"] = {
        f"{repo}/commits": [{"sha": "3f9c2d7", "html_url": f"{base}/commit/3f9c2d7", "commit": {"message": "Raise the limit of Loki\n\nIt was close to it.", "committer": {"date": stamp(time.time() - 7200)}}}],
        f"{repo}/actions/runs": {"workflow_runs": [run(41, "Deploy images", 2, "success"), run(40, "Check linting", 2, "failure"), run(38, "Deploy images", 26, "failure"),
                                                      run(12, "Rotate last month", 24 * 30, "success")]}}


@fault
def vm_deployed(world, since=None):
    """The nightly run of Ansible on the VM, with the kind of line that must not get out."""
    at = since or time.time()
    for index, line in enumerate(["TASK [movies : Write .env] changed: [vm] => (item=PASSWORD=not-a-real-secret)",
                                  "vm : ok=61   changed=3    unreachable=0    failed=0    skipped=9    rescued=0    ignored=0   token=not-a-real-secret"]):
        world.logs.write({"service": "homecloud-update", "node": "vm", "job": "journal"}, line, at + index)


# ----------------------------------------------------------------------------------------------------------------------
# Handrail itself
# ----------------------------------------------------------------------------------------------------------------------
@fault
def postgres_stopped(world, since=None):
    """The Pi is on, and PostgreSQL on it is not. A restart of the Pi starts it."""
    series = world.target("postgres", "postgres:9187").one("pg_up")
    series.set(0, since=since)
    world.cut.add("database")

    def back():
        world.cut.discard("database")
        series.set(1)
    world.machines["postgres"].facts.setdefault("on_boot", []).append(lambda: world.later(3, back, "PostgreSQL starts"))


def set_database_password(password):
    connection = pg8000.native.Connection("postgres", host="database", password=os.environ["SIM_DB_PASSWORD"], database="handrail")
    connection.run("ALTER ROLE handrail PASSWORD '" + password.replace("'", "") + "'")
    # Who is in already would stay in
    connection.run("SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = 'handrail'")
    connection.close()


@fault
def database_password_changed(world, since=None):
    """PostgreSQL has another password than Handrail, until the secret is loaded again."""
    def change(tries=30):
        try:
            set_database_password("another-one")
        except Exception:  # noqa: BLE001 - PostgreSQL still starts
            if tries:
                world.later(1, lambda: change(tries - 1), "another password")
    change()
    when(world, "secret_synced", lambda: set_database_password(os.environ["SIM_DB_PASSWORD"]), namespace="monitoring", name="handrail-database")
