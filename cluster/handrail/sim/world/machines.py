"""What the commands on a simulated Pi or VM answer.

The real homecloud-handrail.sh runs in the machine's container, behind a real sshd. systemctl, journalctl,
docker and the like are small stand-ins there that ask here. So what Handrail sends is judged by the real
script, and what the script does is answered from the same model as the metrics and Kubernetes.
"""
import fnmatch
import re
import time
import uuid

from .baseline import iso

DAY = 86400


def unit_name(text):
    return text if "." in text.rsplit("@", 1)[-1] or text.endswith(".service") else text + ".service"


def find_units(machine, pattern):
    pattern = unit_name(pattern)
    return {name: unit for name, unit in machine.units.items() if fnmatch.fnmatch(name, pattern)}


def since_of(text, now):
    if text.startswith("@"):
        return float(text[1:])
    found = re.fullmatch(r"-(\d+)([dhm])", text)
    if found:
        return now - int(found.group(1)) * {"d": DAY, "h": 3600, "m": 60}[found.group(2)]
    return 0


class Commands:
    def __init__(self, world):
        self.world = world

    def run(self, name, argv, stdin=""):
        """(exit code, output) of one command on one machine."""
        machine = self.world.machines.get(name)
        if not machine:
            return 127, f"no machine {name}\n"
        self.world.emit("machine", machine=name, argv=" ".join(argv), quiet=argv[0] in ("mountpoint", "journalctl", "uptime", "vcgencmd", "free", "df", "cat"))
        machine.calls.append((time.time(), list(argv)))
        handler = getattr(self, "do_" + argv[0].replace("-", "_"), None)
        if not handler:
            return 0, ""
        result = handler(machine, argv[1:], stdin)
        return result if isinstance(result, tuple) else (0, result or "")

    # ---- systemd ----
    def do_systemctl(self, machine, args, _):
        verb = args[0]
        rest = [arg for arg in args[1:] if not arg.startswith("-") and arg not in ("ActiveState", "Result", "Job")]
        if verb == "show":
            unit = machine.unit(unit_name(rest[0]))
            return f"ActiveState={unit.active}\nResult={unit.result}\nJob={unit.job}\n"
        if verb == "list-units":
            return "".join(f"{name} loaded failed failed\n" for name, unit in machine.units.items() if unit.active == "failed")
        if verb == "reset-failed":
            for unit in find_units(machine, rest[0]).values() if rest else machine.units.values():
                if unit.active == "failed":
                    unit.active, unit.result = "inactive", "success"
            return ""
        if verb in ("start", "restart"):
            return self.start(machine, unit_name(rest[0]), wait="--no-block" not in args)
        if verb == "stop":
            unit = machine.unit(unit_name(rest[0]))
            unit.active, unit.job = "inactive", ""
            self.world.emit("unit_stopped", machine=machine.name, unit=unit_name(rest[0]))
            return ""
        if verb in ("reboot", "poweroff"):
            self.power(machine, verb, 0)
        return ""

    def do_systemd_run(self, machine, args, _):
        delay = next((int(arg.split("=")[1]) for arg in args if arg.startswith("--on-active=")), 0)
        command = [arg for arg in args if not arg.startswith("-")]
        if command[:1] == ["systemctl"] and command[1] in ("reboot", "poweroff"):
            self.power(machine, command[1], delay)
        return ""

    def start(self, machine, name, wait):
        unit = machine.unit(name)
        service = name in ("k3s.service", "k3s-agent.service")
        now = time.time()
        unit.started_at = now
        unit.log.append((now, f"Starting {name}..."))
        self.world.emit("unit_started", machine=machine.name, unit=name)
        if service:
            trouble = machine.facts.get("kubernetes_broken")
            if trouble and trouble.get("heals") == "restart":
                machine.facts.pop("kubernetes_broken")
                trouble = None
                self.world.emit("healed", what=f"Kubernetes on {machine.name}", by="restart")
            if machine.role == "master" and machine.facts.get("ssd") != "mounted":
                trouble = trouble or {"says": ["level=fatal msg=\"starting kubernetes: preparing server: /var/lib/rancher/k3s/server: no such file or directory\""]}
            if trouble:
                unit.active, unit.result = "failed", "exit-code"
                unit.log += [(now + 0.1 * index, line) for index, line in enumerate(trouble.get("says", []))]
                return (1, f"Job for {name} failed because the control process exited with error code.\n") if wait else ""
            unit.active, unit.result = "active", "success"
            unit.log.append((now, f"Started {name} - Lightweight Kubernetes."))
            return ""
        unit.active, unit.job = "activating", str(int(now) % 100000)
        for index, line in enumerate(lines_of(unit.says, machine)):
            unit.log.append((now + 0.05 * (index + 1), line))

        def done():
            ended = time.time()
            unit.job = ""
            works = unit.ends == "success"
            unit.active, unit.result = ("inactive", "success") if works else ("failed", unit.ends)
            effect = next((work for prefix, work in EFFECTS.items() if name.startswith(prefix)), None)
            if effect:
                effect(self.world, machine, name, unit, works)
            for index, line in enumerate(lines_of(unit.says_after, machine)):
                unit.log.append((ended + 0.01 * index, line))
            unit.log.append((ended + 1, f"{name}: Deactivated successfully." if works else f"{name}: Main process exited, code=exited, status=1/FAILURE"))
            self.world.emit("unit_done", machine=machine.name, unit=name, worked=works)
        self.world.later(unit.takes, done, f"{machine.name} {name}")
        return ""

    def power(self, machine, verb, delay):
        self.world.emit("power", machine=machine.name, verb=verb)

        def off():
            machine.power.set(0)
            for name in ("k3s.service", "k3s-agent.service"):
                if name in machine.units:
                    machine.units[name].active = "inactive"
            self.world.emit("machine_off", machine=machine.name)
        self.world.later(delay, off, f"{machine.name} goes off")
        if verb == "reboot" and not machine.facts.get("does_not_start"):
            self.world.later(delay + self.world.facts.get("reboot_seconds", 12), lambda: self.boot(machine), f"{machine.name} starts")

    def boot(self, machine):
        """It starts again, as after its power came back."""
        now = time.time()
        machine.previous_boot = [entry for entry in machine.kernel if entry[0] > now - 3600][-20:] or machine.previous_boot
        machine.boot_id = str(uuid.uuid4())
        machine.booted_at = now
        machine.power.set(1)
        machine.linux.set(1)
        machine.network.set(1)
        machine.facts["throttled"] = machine.facts.get("throttled_after_boot", "0x0")
        try:
            self.world.node(machine.name).one("node_boot_time_seconds").set(now)
        except KeyError:
            pass
        if machine.role == "master" and machine.facts.get("ssd") != "mounted" and not machine.facts.get("ssd_dead"):
            # Also when it came back under another name, which only a restart notices
            machine.facts.pop("ssd_gone", None)
            machine.facts["ssd"] = "mounted"
            self.world.emit("ssd", machine=machine.name, state="mounted")
        for name in ("k3s.service", "k3s-agent.service"):
            if name in machine.units:
                self.start(machine, name, wait=False)
        if self.world.logs:
            self.world.logs.kernel(machine, "Booting Linux on physical CPU 0x0000000000 [0x414fd0b1]", now)
        for hook in list(machine.facts.get("on_boot", [])):
            hook()
        self.world.emit("machine_on", machine=machine.name)

    def do_journalctl(self, machine, args, _):
        now = time.time()
        units, since, count, kernel, previous, plain = [], 0, None, False, False, False
        index = 0
        while index < len(args):
            arg = args[index]
            if arg == "-u":
                units.append(args[index + 1])
                index += 1
            elif arg == "--since":
                since = since_of(args[index + 1], now)
                index += 1
            elif arg == "-n":
                count = int(args[index + 1])
                index += 1
            elif arg == "-o":
                plain = args[index + 1] == "cat"
                index += 1
            elif arg == "-p":
                index += 1
            elif arg == "-k":
                kernel = True
            elif arg == "-b":
                previous = args[index + 1] == "-1" if index + 1 < len(args) else False
                index += 1 if previous else 0
            index += 1
        if previous:
            entries = [(at, "kernel", text) for at, text in machine.previous_boot]
        elif kernel:
            entries = [(at, "kernel", text) for at, text in machine.kernel]
        else:
            entries = [(at, name.removesuffix(".service"), text) for pattern in units
                       for name, unit in find_units(machine, pattern).items() for at, text in unit.log]
        entries = sorted(entry for entry in entries if since <= entry[0] <= now + 1)
        if count:
            entries = entries[-count:]
        if plain:
            return "".join(f"{text}\n" for _, _, text in entries)
        return "".join(f"{iso(at)} {machine.name} {source}[{400 + len(source)}]: {text}\n" for at, source, text in entries)

    # ---- a Pi ----
    def do_cat(self, machine, args, _):
        return machine.boot_id + "\n"

    def do_uptime(self, machine, args, _):
        up = time.time() - machine.booted_at
        load = machine.facts.get("load", "0.52, 0.48, 0.44")
        days = f"{int(up // DAY)} days, " if up >= DAY else ""
        return f" {time.strftime('%H:%M:%S', time.gmtime())} up {days}{int(up % DAY // 3600)}:{int(up % 3600 // 60):02d},  0 users,  load average: {load}\n"

    def do_vcgencmd(self, machine, args, _):
        if machine.role == "vm":
            return 127, "vcgencmd: command not found\n"
        if args[0] == "get_throttled":
            return f"throttled={machine.facts.get('throttled', '0x0')}\n"
        if args[0] == "measure_temp":
            try:
                value = self.world.node(machine.name).one("node_thermal_zone_temp").now()
            except KeyError:
                value = 48.0
            return f"temp={value:.1f}'C\n"
        return ""

    def do_free(self, machine, args, _):
        target = self.world.node(machine.name)
        total = target.one("node_memory_MemTotal_bytes").now() / 2 ** 30
        free = target.one("node_memory_MemAvailable_bytes").now() / 2 ** 30
        return ("               total        used        free      shared  buff/cache   available\n"
                f"Mem:           {total:.1f}Gi       {total - free:.1f}Gi       {free / 3:.1f}Gi       0.1Gi       {free * 0.7:.1f}Gi       {free:.1f}Gi\n")

    def do_df(self, machine, args, _):
        target = self.world.node(machine.name)
        lines = ["Filesystem      Size  Used Avail Use% Mounted on"]
        for series in target.find("node_filesystem_size_bytes"):
            mount = series.labels["mountpoint"]
            if mount == "/mnt/ssd" and machine.facts.get("ssd") == "unmounted":
                continue
            size = series.now() / 2 ** 30
            free = target.one("node_filesystem_avail_bytes", mountpoint=mount).now() / 2 ** 30
            lines.append(f"{series.labels['device']:<15} {size:>4.0f}G {size - free:>4.0f}G {free:>4.0f}G {100 * (1 - free / size):>3.0f}% {mount}")
        return "\n".join(lines) + "\n"

    def do_mountpoint(self, machine, args, _):
        path = [arg for arg in args if not arg.startswith("-")][0]
        ssd = machine.facts.get("ssd")
        mounted = {"/mnt/ssd": ssd in ("mounted", "partly"), "/var/lib/rancher/k3s": ssd == "mounted"}.get(path, False)
        return (0 if mounted else 1), ""

    def do_mount(self, machine, args, _):
        path = args[-1]
        if machine.facts.get("ssd_gone") or machine.facts.get("ssd_dead"):
            return 32, f"mount: {path}: can't find UUID=3f1c0a52-91d7-4e0b-b1b8-homecloudssd.\n"
        now = machine.facts.get("ssd")
        if path == "/mnt/ssd" and now == "unmounted":
            machine.facts["ssd"] = "partly"
        elif path == "/var/lib/rancher/k3s" and now == "partly":
            machine.facts["ssd"] = "mounted"
            self.world.emit("ssd", machine=machine.name, state="mounted")
        return ""

    def do_umount(self, machine, args, _):
        path = [arg for arg in args if not arg.startswith("-")][0]
        if machine.facts.get("ssd_busy"):
            return 32, f"umount: {path}: target is busy.\n"
        now = machine.facts.get("ssd")
        if path == "/var/lib/rancher/k3s" and now == "mounted":
            machine.facts["ssd"] = "partly"
        elif path == "/mnt/ssd" and now == "partly":
            machine.facts["ssd"] = "unmounted"
            self.world.emit("ssd", machine=machine.name, state="unmounted")
        else:
            return 32, f"umount: {path}: not mounted.\n"
        return ""

    def do_ping(self, machine, args, _):
        address = args[-1]
        other = next((found for found in self.world.machines.values() if found.address == address), None)
        return (0 if other and other.pings() else 1), ""

    def do_ip(self, machine, args, _):
        address = args[-1]
        other = next((found for found in self.world.machines.values() if found.address == address), None)
        if not other:
            return ""
        # The network card answers this even when Linux hangs
        there = other.power.now() and other.network.now()
        return f"{address} dev eth0 lladdr dc:a6:32:1f:{other.address.split('.')[-1]:0>2}:7a {'REACHABLE' if there else 'FAILED'}\n" if there else f"{address} dev eth0 FAILED\n"

    def do_k3s(self, machine, args, _):
        if args[:1] == ["--version"]:
            return f"k3s version {machine.facts.get('k3s_version', 'v1.37.4+k3s1')} (sim)\ngo version go1.25\n"
        if args[:2] == ["certificate", "check"]:
            return machine.facts.get("certificates", "CERTIFICATE        SUBJECT                 STATUS  EXPIRES\nclient-kubelet    CN=system:node          OK      2027-11-02T10:00:00Z\nserving-kubelet   CN=%s                   OK      2027-11-02T10:00:00Z\n" % machine.name)
        if args[:3] == ["crictl", "rmi", "--prune"]:
            unused = machine.facts.pop("unused_images", ["docker.io/library/busybox:1.36"])
            hook = machine.facts.pop("on_clean_images", None)
            if hook:
                hook()
            return "".join(f"Deleted: {image}\n" for image in unused)
        return ""

    def do_dpkg(self, machine, args, _):
        path = args[-1]
        package = machine.facts.get("packages", {}).get(path)
        return f"{package}: {path}\n" if package else (1, f"dpkg-query: no path found matching pattern {path}\n")

    def do_apt_get(self, machine, args, _):
        packages = [arg for arg in args if not arg.startswith("-") and arg != "install"]
        repaired = machine.facts.setdefault("repaired", [])
        repaired += packages
        hook = machine.facts.get("on_repair")
        if hook:
            hook(packages)
        return "".join(f"Preparing to unpack .../{package}.deb ...\nSetting up {package} ...\n" for package in packages)

    # ---- the VM ----
    def do_docker(self, machine, args, stdin):
        containers = machine.containers
        if args[0] == "restart":
            container = containers[args[-1]]
            container["log"].append((time.time(), f"{args[-1]} stopping"))
            container["state"], before = "restarting", container.get("health")
            trouble = container.get("broken")

            def up():
                if trouble and trouble.get("heals") != "restart":
                    container.update(state="exited", health="unhealthy" if before else None)
                else:
                    container.pop("broken", None)
                    container.update(state="running", health="healthy" if before else None)
                container["log"].append((time.time(), f"{args[-1]} started"))
                self.world.emit("container_restarted", container=args[-1], works=container["state"] == "running")
            self.world.later(self.world.facts.get("container_seconds", 4), up, f"restart {args[-1]}")
            return args[-1] + "\n"
        if args[0] == "inspect":
            container = containers.get(args[-1])
            if not container:
                return 1, f"Error: No such object: {args[-1]}\n"
            return (container.get("health") or container["state"]) + "\n"
        if args[0] == "logs":
            container = containers.get(args[-1])
            return "".join(f"{text}\n" for _, text in (container or {"log": []})["log"][-40:])
        if args[0] == "exec" and "curl" in args:
            return machine.facts.get("vpn_address", "") + "\n" if containers.get("gluetun", {}).get("state") == "running" else ""
        if args[0] == "compose":
            self.world.emit("compose", machine=machine.name, argv=" ".join(args))
            hook = machine.facts.get("on_compose")
            if hook:
                hook(args)
            return " Container started\n"
        return ""

    def do_curl(self, machine, args, _):
        return machine.facts.get("home_address", "") + "\n"


def lines_of(source, machine):
    return list(source(machine) if callable(source) else source)


# ----------------------------------------------------------------------------------------------------------------------
# What a job writes down when it ends, as the real scripts do in their metrics files
# ----------------------------------------------------------------------------------------------------------------------
def disk_check(world, machine, name, unit, works):
    kind = name.split("@")[1].removesuffix(".service")
    target = world.node(machine.name)
    now = time.time()
    if kind == "write":
        for line in machine.facts.get("write_test_says", []):
            unit.log.append((now, line))
        unit.log.append((now, "INFO The write test ended"))
        target.one("homecloud_disk_write_test_last_run_timestamp_seconds").set(now)
    elif kind == "files":
        damaged = machine.facts.get("damaged", [])
        for group in ("system", "images", "databases", "files"):
            found = [path for found_kind, path in damaged if found_kind == group]
            for path in found:
                unit.log.append((now, f"ERROR Damaged ({group}): {path}"))
            unit.log.append((now, f"INFO Checked {group}: {len(found)} damaged"))
            target.one("homecloud_disk_damaged_files", kind=group).set(len(found))
        target.one("homecloud_disk_files_last_run_timestamp_seconds").set(now)
    elif kind == "read":
        unit.log.append((now, "INFO Read all of mmcblk0, with 0 errors"))
        target.one("homecloud_disk_read_last_run_timestamp_seconds").set(now)


def backup(world, machine, name, unit, works):
    target = world.node(machine.name)
    now = time.time()
    title = unit.title
    target.one("homecloud_backup_success", backup=title).set(1 if works else 0)
    target.one("homecloud_backup_last_run_timestamp_seconds", backup=title).set(now)
    if works:
        target.one("homecloud_backup_last_success_timestamp_seconds", backup=title).set(now)
        unit.log.append((now, f"{title} worked"))


def restore_test(world, machine, name, unit, works):
    target = world.node(machine.name)
    now = time.time()
    target.one("homecloud_restore_test_success").set(1 if works else 0)
    target.one("homecloud_restore_test_last_run_timestamp_seconds").set(now)
    if works:
        target.one("homecloud_restore_test_last_success_timestamp_seconds").set(now)
        unit.log.append((now, "48213 rows in assets. The backup can be restored"))


def update(world, machine, name, unit, works):
    world.node(machine.name).one("homecloud_update_success").set(1 if works else 0)
    if works:
        unit.log.append((time.time(), "Updated. Every service is healthy"))


def patch(world, machine, name, unit, works):
    target = world.node(machine.name)
    target.one("homecloud_patch_success").set(1 if works else 0)
    if works:
        target.one("homecloud_patch_last_success_timestamp_seconds").set(time.time())
        unit.log.append((time.time(), "Patched. Nothing needs a restart"))


EFFECTS = {"homecloud-disk-check@": disk_check, "homecloud-backup@": backup, "homecloud-restore-test@": restore_test,
           "homecloud-update.": update, "homecloud-patch": patch}
