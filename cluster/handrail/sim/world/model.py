"""The simulated HomeCloud: numbers over time, machines, and a list of what happened."""
import hashlib
import json
import threading
import time
import uuid

# Counters count from here, so that they never go down
ORIGIN = time.time() - 20 * 86400


def noise(key, at, period=60):
    """The same number between -1 and 1 for the same minute, so history and now agree."""
    digest = hashlib.md5(f"{key}:{int(at // period)}".encode()).digest()
    return int.from_bytes(digest[:4], "big") / 2 ** 31 - 1


class Series:
    """A gauge. Its value is a number, None for "not there", or a function of the time."""
    kind = "gauge"

    def __init__(self, name, labels=None, value=0, wobble=0, deep=False):
        self.name = name
        self.labels = {key: str(item) for key, item in (labels or {}).items()}
        self.changes = [(float("-inf"), value)]
        self.wobble = wobble
        # Kept for 14 days of history instead of 6 hours
        self.deep = deep
        # Set by a scenario: derived.py leaves it alone from then on
        self.pinned = False
        self.key = name + json.dumps(self.labels, sort_keys=True)

    def set(self, value, since=None):
        """From then on. What was planned for later is forgotten."""
        since = time.time() if since is None else since
        self.changes = [change for change in self.changes if change[0] < since] + [(since, value)]
        return self

    def pin(self, value, since=None):
        self.pinned = True
        return self.set(value, since)

    def last(self):
        return self.changes[-1][1]

    def plain(self, at):
        value = None
        for since, candidate in self.changes:
            if since > at:
                break
            value = candidate
        return value(at) if callable(value) else value

    def at(self, at):
        value = self.plain(at)
        if value is None:
            return None
        return value + self.wobble * noise(self.key, at) if self.wobble else value

    def now(self):
        return self.at(time.time())


class Counter(Series):
    """What is set is how fast it grows, each second. None: it is not there."""
    kind = "counter"

    def at(self, at):
        if self.plain(at) is None:
            return None
        total = 0.0
        for index, (since, rate) in enumerate(self.changes):
            start = max(since, ORIGIN)
            end = min(self.changes[index + 1][0] if index + 1 < len(self.changes) else at, at)
            if end > start and rate:
                total += (rate(start) if callable(rate) else rate) * (end - start)
        return total


class Target:
    """What Prometheus scrapes under one job and instance."""

    def __init__(self, job, instance, machine=None, workload=None, honor=False, derived=None):
        self.job = job
        # For the pods of a deployment this is the Pi the pod runs on, which can change
        self.instance = instance
        # Off when this machine is off or hangs
        self.machine = machine
        # (namespace, name): there is a target only while a pod of it runs. See derived.py
        self.workload = workload
        self.honor = honor
        # Which part of derived.py computes its series from the objects in Kubernetes
        self.derived = derived
        # 1: answers. 0: does not. None: there is no such target, so not even "up"
        self.reachable = Series("up", value=1)
        self.series = {}

    def add(self, series):
        self.series[series.key] = series
        return series

    # "metric" is positional, because "name" is also a label
    def gauge(self, metric, value=0, /, wobble=0, deep=False, **labels):
        return self.add(Series(metric, labels, value, wobble, deep))

    def counter(self, metric, rate=0, /, deep=False, **labels):
        return self.add(Counter(metric, labels, rate, deep=deep))

    def find(self, metric, /, **labels):
        return [series for series in self.series.values()
                if series.name == metric and all(series.labels.get(key) == str(value) for key, value in labels.items())]

    def one(self, metric, /, **labels):
        found = self.find(metric, **labels)
        if len(found) != 1:
            raise KeyError(f"{self.job}/{self.instance} has {len(found)} series {metric}{labels}")
        return found[0]

    def state(self, at):
        """1, 0 or None, as "reachable" above."""
        reachable = self.reachable.at(at)
        if reachable is None:
            return None
        if self.machine is not None and not self.machine.answers(at):
            return 0
        return 1 if reachable else 0


class Unit:
    """A systemd unit on a machine, as far as homecloud-handrail.sh looks at it."""

    def __init__(self, active="inactive", result="success", log=None):
        self.active = active
        self.result = result
        self.job = ""
        self.log = list(log or [])
        # What "systemctl start" does: seconds until it ends, and how
        self.takes = 4
        self.ends = "success"
        # What it writes while it runs, and when it ends: lists of lines, or functions that return them
        self.says = []
        self.says_after = []
        self.title = ""
        self.started_at = None


class Machine:
    def __init__(self, name, role, address, port=22):
        self.name = name
        self.role = role  # master, worker, postgres or vm
        self.address = address
        self.port = port
        self.power = Series("power", value=1)   # 0: no power
        self.linux = Series("linux", value=1)   # 0: it hangs. The network card still answers
        self.network = Series("network", value=1)  # 0: the cable is out
        self.boot_id = str(uuid.uuid4())
        self.booted_at = time.time() - 9 * 86400
        self.units = {}
        self.facts = {}
        self.files = {}
        self.calls = []
        self.kernel = []
        self.previous_boot = []
        self.containers = {}

    def answers(self, at=None):
        at = time.time() if at is None else at
        return bool(self.power.at(at) and self.linux.at(at) and self.network.at(at))

    def pings(self, at=None):
        at = time.time() if at is None else at
        return bool(self.power.at(at) and self.network.at(at) and self.linux.at(at))

    def holds(self, fingerprints):
        """Its container reports a fingerprint of each secret in its files. "on_secret" is told of a new one."""
        before, self.files = self.files, dict(fingerprints)
        for name, now in self.files.items():
            if before and before.get(name) != now:
                for hook in list(self.facts.get("on_secret", [])):
                    hook(name)

    def unit(self, name):
        if name not in self.units:
            self.units[name] = Unit()
        return self.units[name]


class World:
    def __init__(self):
        self.lock = threading.RLock()
        self.started = time.time()
        self.targets = {}
        self.machines = {}
        self.journal = []
        self.listeners = []
        self.timers = []
        self.kube = None
        self.logs = None
        self.settings = {}
        self.facts = {}
        self.devices = []
        self.people = []
        # What a scenario turned off: "prometheus", "loki", "alertmanager", "database", "handrail-metrics", ...
        self.cut = set()

    # ---- metrics ----
    def target(self, job, instance=None, machine=None, **options):
        key = (job, instance)
        if key not in self.targets:
            self.targets[key] = Target(job, instance, self.machines.get(machine) if isinstance(machine, str) else machine, **options)
        return self.targets[key]

    def node(self, name):
        """The node exporter of a Pi or of the VM."""
        job = "vm" if name == "vm" else "raspberry-pi-nodes"
        return self.targets[(job, f"{name}:9100")]

    # ---- what happened ----
    def emit(self, kind, **details):
        """Tells the faults and the verifier that something happened."""
        quiet = details.pop("quiet", False)
        event = {"at": time.time(), "kind": kind, **details}
        if not quiet:
            print(f"[{kind}] " + " ".join(f"{key}={str(value)[:160]!r}" for key, value in details.items()), flush=True)
        with self.lock:
            self.journal.append(event)
            del self.journal[:-2000]
            listeners = list(self.listeners)
        for listener in listeners:
            try:
                listener(event)
            except Exception:  # noqa: BLE001
                import traceback
                traceback.print_exc()
        return event

    def on(self, listener):
        self.listeners.append(listener)

    def later(self, seconds, action, label=""):
        with self.lock:
            self.timers.append((time.time() + seconds, action, label))

    def tick(self):
        now = time.time()
        with self.lock:
            due = [timer for timer in self.timers if timer[0] <= now]
            self.timers = [timer for timer in self.timers if timer[0] > now]
        for _, action, label in sorted(due, key=lambda timer: timer[0]):
            try:
                action()
            except Exception:  # noqa: BLE001
                import traceback
                print(f"A timer failed: {label}")
                traceback.print_exc()
