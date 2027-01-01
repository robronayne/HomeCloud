#!/usr/bin/env python3
"""The test page of the simulation: break something here, and repair it in Handrail in another window.

Started by "bin/qa lab". Only this computer can open it. It needs nothing but Python 3.9, and works only on the
containers of homecloud-qa: it never uses kubectl, SSH or files of this computer."""
import collections, http.server, json, pathlib, shutil, subprocess, sys, threading, time, urllib.parse, urllib.request

from scenarios import BY_ID, NOT_HERE, SCENARIOS

PORT = 3500
HOSTS = {f"localhost:{PORT}", f"127.0.0.1:{PORT}"}
HERE = pathlib.Path(__file__).resolve().parent
# Not localhost, so that its login does not replace the one of a Handrail on another port
HANDRAIL = "http://127.0.0.1:3400"
REMEMBERED = "/root/qa-lab.json"  # In a container, so that "bin/qa down" forgets it too
PRESSED = """select coalesce(json_agg(c), '[]') from (select id, title, state, error, dry_run, extract(epoch from started_at) as started,
  extract(epoch from finished_at) as finished, steps from handrail.commands order by started_at desc limit 25) c"""
STARTING = ("nsenter: ", "Failed to connect to bus", "Transport endpoint")
BUSY = ("deadline exceeded", "imeout", "timed out", "Unable to connect", "refused", "not ready", "ServiceUnavailable", "unable to handle the request", "etcdserver")
trusted = set()


def container(service):
    """Refuses everything that is not part of the simulation."""
    name = f"homecloud-qa-{service}-1"
    if name not in trusted:
        found = subprocess.run(["docker", "inspect", "--format", '{{index .Config.Labels "com.docker.compose.project"}}/{{index .Config.Labels "com.docker.compose.service"}}', name],
                               capture_output=True, text=True, timeout=20)
        if found.stdout.strip() != f"homecloud-qa/{service}":
            raise RuntimeError(f"{service} is not running. See: bin/qa up")
        trusted.add(name)
    return name


def command(where, text):
    if where.startswith("plug:"):
        name = container(where[5:])
        if text == "check-drive":  # Linux keeps counting old errors until the drive was checked. It is unplugged now
            return ["docker", "exec", name, "sh", "-c", 'sleep 1; [ "$(/sim/power state)" = off ] || exit 1; '
                    'for l in $(losetup -j /disk/drive.img | cut -d: -f1); do losetup -d $l; done; e2fsck -fy /disk/drive.img; [ $? -lt 4 ]']
        return ["docker", "exec", name, "/sim/power", *text.split()]
    if where == "internet":
        return ["docker", "exec", container(where), "/internet/switch", *text.split()]
    if where in ("control", "laptop"):
        return ["docker", "exec", container(where), "sh", "-c", text]
    return ["docker", "exec", container(where), "/sim/power", "enter", "sh", "-c", text]


def run(where, text, timeout=600):  # A full memory makes everything ten times as slow
    done = subprocess.run(command(where, text), capture_output=True, text=True, timeout=timeout)
    return done.returncode, (done.stdout + done.stderr).strip()


class Lab:
    def __init__(self):
        self.lock = threading.RLock()
        self.runs, self.job = {}, None
        self.events = collections.deque(maxlen=300)
        self.facts, self.pressed, self.machines = {}, [], {}
        self.window, self.before, self.looked, self.shown = None, {}, 0, None
        self.recall()
        for task, every in ((self.look, 2), (self.look_at_machines, 5)):
            threading.Thread(target=self.forever, args=(task, every), daemon=True).start()

    def forever(self, task, every):
        while True:
            try:
                if time.time() - self.looked < 30 or self.active():
                    task()
            except Exception as error:  # The next look may work, such as after a power cut
                if task == self.look:
                    self.window = None
                print(f"{task.__name__}: {error}", file=sys.stderr)
            time.sleep(every)

    # -------------------------------------------------------------- What runs, also after a restart of this page
    def active(self):
        return [r for r in self.runs.values() if r["state"] not in ("over", "failed-undone")]

    def recall(self):
        try:
            code, text = run("control", f"cat {REMEMBERED}", 20)
            if code == 0:
                self.runs = {k: v for k, v in json.loads(text).items() if k in BY_ID}
                for r in self.runs.values():
                    if r["state"] in ("starting", "fixing", "undoing"):
                        r["state"] = "unsure"
        except (RuntimeError, ValueError, subprocess.SubprocessError) as error:
            print(error, file=sys.stderr)

    def remember(self):
        with self.lock:
            text = json.dumps(self.runs)
        subprocess.run(["docker", "exec", "-i", container("control"), "sh", "-c", f"cat > {REMEMBERED}"], input=text, text=True, timeout=20)

    def tell(self, kind, text, tone="info"):
        self.events.append({"id": f"lab{time.time_ns()}", "at": time.time(), "kind": kind, "text": text, "tone": tone})

    # -------------------------------------------------------------- Breaking and repairing
    def do(self, what, name):
        scenario = BY_ID[name]
        with self.lock:
            if self.job:
                return "Something else is running. Wait until it is done"
            now = self.runs.get(name)
            if what == "start":
                if now and now["state"] != "over":
                    return "This runs already"
                if scenario.get("needs") and scenario["needs"] not in self.things("node"):
                    return f"There is no {scenario['needs']}"
                if shutil.disk_usage("/").free < 3 * 2**30:
                    return "Less than 3 GB is free on this computer. Make room first"
                if not self.fresh():
                    return "The monitoring of the simulation does not answer, so you would not see what happens. Wait until it does"
                self.runs[name] = {"id": name, "state": "starting", "marks": {"started": time.time()}, "log": []}
            elif not now or now["state"] == "over":
                return "This does not run"
            else:
                now["state"] = {"fix": "fixing", "undo": "undoing"}[what]
            self.job = {"what": what, "id": name, "since": time.time()}
        threading.Thread(target=self.work, args=(what, scenario), daemon=True).start()
        return None

    def work(self, what, scenario):
        r = self.runs[scenario["id"]]
        self.tell("you", {"start": "You broke something: ", "fix": f"By hand, {scenario.get('fix', [''])[0].lower()}: ", "undo": "Putting everything back: "}[what] + scenario["title"], "warn" if what == "start" else "info")
        steps = scenario["fix"][1] if what == "fix" else scenario[what]
        problem = None
        for where, text in steps:
            try:
                # A busy API answers too late, and a machine that was just turned on lets nobody in yet
                tries, passing = (10, BUSY) if where == "control" else (30, STARTING) if what == "undo" else (1, ())
                for _ in range(tries):
                    code, output = run(where, text)
                    if not code or not any(words in output for words in passing):
                        break
                    time.sleep(2)
            except (RuntimeError, subprocess.TimeoutExpired) as error:
                code, output = 1, "no answer within 10 minutes" if isinstance(error, subprocess.TimeoutExpired) else str(error)
            r["log"].append({"at": time.time(), "where": where, "command": text, "output": output[-1500:], "ok": code == 0})
            r["log"] = r["log"][-30:]
            if code:
                problem = f"{where}: {output[-200:] or 'it failed'}"
                self.tell("you", f"That did not work on {problem}", "bad")
                if what != "undo":
                    break
        now = time.time()
        with self.lock:
            if what == "start":
                r["state"] = "failed" if problem else "broken"
                r["marks"]["broken"] = now
            elif what == "fix":
                r["state"] = "broken" if problem else "fixed"
                if not problem:
                    r["marks"]["fixed"] = now
            else:
                r["state"] = "failed" if problem else "over"
                r["marks"]["over"] = now
                if not problem:
                    self.tell("you", f"Everything is back: {scenario['title']}", "good")
            r["problem"] = problem
            self.job = None
        try:
            self.remember()
        except (RuntimeError, subprocess.SubprocessError) as error:
            print(error, file=sys.stderr)

    def alerts_fast(self, on):
        with self.lock:
            if self.job:
                return "Something else is running. Wait until it is done"
            self.job = {"what": "fast" if on else "real", "id": None, "since": time.time()}

        def work():
            self.tell("you", "Prometheus restarts, so that alerts fire " + ("after about a minute" if on else "at their real times"))
            done = subprocess.run([str(HERE.parent / "bin/qa"), *(["impatient"] if on else ["impatient", "off"])], capture_output=True, text=True)
            self.tell("you", "Prometheus is back" if done.returncode == 0 else f"That did not work: {(done.stderr or done.stdout)[-300:]}", "good" if done.returncode == 0 else "bad")
            self.job = None
        threading.Thread(target=work, daemon=True).start()
        return None

    # -------------------------------------------------------------- Watching
    def things(self, kind):
        return ((self.window or {}).get("things") or {}).get(kind, {})

    def fresh(self):
        alerts = (self.window or {}).get("alerts") or {}
        return bool(alerts.get("rules")) and not alerts.get("error")

    def look(self):
        wanted = {r["id"] for r in self.active()} | ({self.shown} if self.shown in BY_ID else set())
        queries = [("q", BY_ID[i]["line"][2]) for i in sorted(wanted, key=lambda i: i != self.shown)][:4]
        with urllib.request.urlopen("http://127.0.0.1:3401/state?" + urllib.parse.urlencode(queries), timeout=6) as answer:
            window = json.load(answer)
        window["off"] = time.time() - window["now"]  # The clock of Docker can differ
        self.window = window
        if self.fresh():
            self.follow(window["alerts"])

    def follow(self, alerts):
        """Notices when an alert appears or ends, and how far each scenario is."""
        now = {}
        for a in alerts["prometheus"]:
            now[json.dumps(a["labels"], sort_keys=True)] = (a["name"], a["labels"], a["state"])
        arrived = {json.dumps(a["labels"], sort_keys=True): a for a in alerts["arrived"]}
        for key, a in arrived.items():
            now[key] = (a["name"], a["labels"], "arrived")
        now = {k: v for k, v in now.items() if v[0] != "Watchdog"}
        words = {"pending": ("Prometheus noticed it, and waits: ", "warn"), "firing": ("Prometheus fires ", "bad"), "arrived": ("Handrail shows ", "bad")}
        if self.before is not None:
            for key, (name, labels, state) in now.items():
                if self.before.get(key, (0, 0, None))[2] != state:
                    self.tell("alert", words[state][0] + called(name, labels), words[state][1])
            for key, (name, labels, state) in self.before.items():
                if key not in now:
                    self.tell("alert", f"Over: {called(name, labels)}", "good")
        self.before = now
        changed = False
        for r in self.active():
            name, labels = BY_ID[r["id"]]["alert"]
            mine = [(k, v) for k, v in now.items() if v[0] == name and labels.items() <= v[1].items()]
            marks, order = r["marks"], ["pending", "firing", "arrived"]
            for key, (_, _, state) in mine:
                for stage in order[:order.index(state) + 1]:
                    if stage not in marks:
                        marks[stage], changed = time.time(), True
                if key in arrived:
                    r["fingerprint"], r["alert_title"] = arrived[key]["fingerprint"], arrived[key]["title"]
            if mine:
                marks.pop("cleared", None)
            elif "arrived" in marks and "cleared" not in marks:
                marks["cleared"], changed = time.time(), True
        if changed and not self.job:
            self.remember()

    def look_at_machines(self):
        for service in ("master", "worker1", "worker2", "worker3", "postgres", "vm"):
            try:
                self.machines[service] = {"plug": run("plug:" + service, "state", 15)[1]}
            except RuntimeError:
                self.machines.pop(service, None)
            except subprocess.TimeoutExpired:
                self.machines[service] = {"plug": "?"}
        facts = {}
        for name in {r["id"] for r in self.active()} | ({self.shown} if self.shown in BY_ID else set()):
            facts[name] = []
            for label, where, text in BY_ID[name]["facts"]:
                code, output = run(where, text, 15)
                facts[name].append([label, output.splitlines()[-1][:80] if output and "nsenter" not in output else "no answer"])
        self.facts = facts
        code, output = run("postgres", f"runuser -u postgres -- psql -d handrail -XAtc \"{PRESSED}\"", 15)
        self.pressed = json.loads(output) if code == 0 else None
        for r in self.active():
            # Handrail does not save for which alert it was, so this counts the first one after the alert arrived
            new = [c for c in self.pressed or [] if c["started"] + (self.window or {}).get("off", 0) >= r["marks"].get("arrived", 1e12) and not c["dry_run"]]
            if new and "pressed" not in r["marks"]:
                r["marks"]["pressed"] = min(c["started"] for c in new)

    def state(self, shown):
        self.looked, self.shown = time.time(), shown
        window = self.window or {}
        off = window.get("off", 0)
        feed = list(self.events) + [{**e, "at": e["at"] + off} for e in window.get("happened", [])]
        for c in self.pressed or []:
            if c["started"] > time.time() - 7200:
                step = next((s["label"] for s in c["steps"] if s["state"] in ("running", "failed")), "")
                words = {"running": f", now: {step}" if step else ", running", "done": ", done", "failed": f", failed: {c['error'] or step}", "interrupted": ", interrupted"}
                feed.append({"id": c["id"], "at": c["started"] + off, "kind": "handrail", "text": f"Button: {c['title']}{words[c['state']]}{' (only a try)' if c['dry_run'] else ''}",
                             "tone": {"done": "good", "failed": "bad"}.get(c["state"], "warn")})
        alerts = window.get("alerts") or {}
        return {"now": time.time(), "runs": self.runs, "job": self.job, "facts": self.facts, "machines": self.machines, "connected": bool(self.window),
                "problem": alerts.get("error"), "rules": alerts.get("rules", {}), "alerts": [{"name": v[0], "labels": v[1], "state": v[2], "fingerprint": next((a["fingerprint"] for a in alerts.get("arrived", []) if json.dumps(a["labels"], sort_keys=True) == k), None)} for k, v in (self.before or {}).items()],
                "things": window.get("things", {}), "lines": {i: [[t + off, v] for t, v in window.get("lines", {}).get(BY_ID[i]["line"][2], [])] for i in ([shown] if shown in BY_ID else [])},
                "history": self.pressed is not None, "feed": sorted(feed, key=lambda e: e["at"])[-200:]}


def called(name, labels):
    about = next((labels[k] for k in ("node", "namespace", "name", "claim", "backup", "service", "page", "test", "what") if k in labels), labels.get("instance", ""))
    return f"{name}{f' ({about})' if about else ''}"


class Page(http.server.BaseHTTPRequestHandler):
    def answer(self, body, code=200, kind="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        for name, value in (("Content-Type", kind), ("Content-Length", str(len(data))), ("Cache-Control", "no-store"), ("X-Frame-Options", "DENY")):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        address = urllib.parse.urlparse(self.path)
        if self.headers.get("Host") not in HOSTS:
            self.answer({"error": "Not for other websites"}, 403)
        elif address.path == "/":
            self.answer((HERE / "page.html").read_bytes(), kind="text/html; charset=utf-8")
        elif address.path == "/api/scenarios":
            self.answer({"handrail": HANDRAIL, "scenarios": [{**{k: s.get(k) for k in ("id", "group", "title", "what", "expect", "made_up", "needs")}, "alert": s["alert"][0],
                                                              "fix": s["fix"][0] if "fix" in s else None, "line": s["line"][:2],
                                                              "commands": {k: [[w, t] for w, t in (s[k][1] if k == "fix" else s[k])] for k in ("start", "fix", "undo") if k in s}} for s in SCENARIOS],
                         "not_here": NOT_HERE})
        elif address.path == "/api/state":
            self.answer(lab.state(urllib.parse.parse_qs(address.query).get("shown", [""])[0]))
        else:
            self.answer({"error": "There is no such page"}, 404)

    def do_POST(self):
        # Another website can send a request here, but not with a header of its own
        if self.headers.get("Host") not in HOSTS or self.headers.get("X-QA-Lab") != "yes":
            return self.answer({"error": "Not for other websites"}, 403)
        parts = self.path.strip("/").split("/")
        if len(parts) == 3 and parts[1] in ("start", "fix", "undo") and parts[2] in BY_ID and (parts[1] != "fix" or "fix" in BY_ID[parts[2]]):
            problem = lab.do(parts[1], parts[2])
        elif parts[1:] in (["fast", "on"], ["fast", "off"]):
            problem = lab.alerts_fast(parts[2] == "on")
        else:
            return self.answer({"error": "There is no such button"}, 404)
        self.answer({"error": problem} if problem else {"ok": True}, 409 if problem else 200)

    def log_message(self, *_): pass


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True


if __name__ == "__main__":
    try:
        server = Server(("127.0.0.1", PORT), Page)
    except OSError as error:
        sys.exit(f"Port {PORT} is taken, perhaps by this page in another terminal: {error}")
    lab = Lab()
    print(f"\n  Test page   http://localhost:{PORT}\n  Handrail    {HANDRAIL}   password: only-for-the-simulation\n\nCtrl+C ends the page. What you broke stays broken until you put it back", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        left = [BY_ID[r["id"]]["title"] for r in lab.active()]
        print("\n" + (f"Still broken: {', '.join(left)}. Start the page again to put it back" if left else "Nothing is broken"))
