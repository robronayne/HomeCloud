"""The window into the simulation, for the browser of this computer. Runs in a container of its own in the network of
the house, because Docker on a Mac lets nothing from outside in. It changes nothing by itself.

  :3400   Handrail, as if the browser were at home. It expects https and its real name, so both are put back here
  :3401   what happens in the cluster, as JSON for lab.py: alerts, nodes, pods, and what changed

Kubernetes says by itself when something changes, so this only asks Prometheus and Alertmanager again and again, and
only while somebody looks."""
import base64, collections, http.client, http.server, json, os, ssl, threading, time, urllib.parse, yaml

HANDRAIL = "handrail.homecloud.internal"
DOORS = ["10.77.0.10", "10.77.0.11", "10.77.0.12", "10.77.0.13"]  # Traefik answers on each Pi that runs Kubernetes
LOOK_EVERY, LOOKED_AT_LEAST = 4, 20
MONITORING = "/api/v1/namespaces/monitoring/services/"
CUSTOM = "/apis/homecloud.internal/v1alpha1/"
unchecked = ssl._create_unverified_context()  # Its certificate is made in the simulation


# ------------------------------------------------------------------------------ Handrail
def door(port):
    for address in DOORS:
        link = http.client.HTTPSConnection(address, port, timeout=4, context=unchecked)
        try:
            link.sock = unchecked.wrap_socket(__import__("socket").create_connection((address, port), 4), server_hostname=HANDRAIL)
            link.sock.settimeout(120)
            return link
        except OSError:
            continue
    return None


class Handrail(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def forward(self):
        here = f"http://{self.headers.get('Host', '')}"
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)) or None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection", "accept-encoding")}
        headers["Host"] = HANDRAIL
        for name in ("Origin", "Referer"):
            if name in headers:
                headers[name] = headers[name].replace(here, f"https://{HANDRAIL}")
        link = door(443)
        try:
            if not link:
                raise OSError("no Pi answers")
            link.request(self.command, self.path, body, headers)
            answer = link.getresponse()
            data = answer.read()
        except (OSError, http.client.HTTPException) as error:
            return self.say(502, f"Handrail of the simulation cannot be reached: {error}\n".encode(), [("Content-Type", "text/plain")])
        finally:
            if link:
                link.close()
        out = []
        for name, value in answer.getheaders():
            if name.lower() in ("connection", "transfer-encoding", "content-length", "keep-alive"):
                continue
            if name.lower() == "location":
                value = value.replace(f"https://{HANDRAIL}", here)
            if name.lower() == "set-cookie":  # Safari keeps no secure cookie of a page without https
                value = "; ".join(part for part in value.split("; ") if part.lower() != "secure")
            out.append((name, value))
        self.say(answer.status, data, out)

    def say(self, status, data, headers):
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        if status not in (204, 304):
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD" and status not in (204, 304):
            self.wfile.write(data)

    do_GET = do_POST = do_HEAD = do_DELETE = do_PUT = do_PATCH = forward
    def log_message(self, *_): pass


# ------------------------------------------------------------------------------ Kubernetes
class Cluster:
    def __init__(self):
        config = yaml.safe_load(open(os.environ.get("KUBECONFIG", "/root/.kube/k3sconfig")))
        cluster, user = config["clusters"][0]["cluster"], config["users"][0]["user"]
        address = urllib.parse.urlparse(cluster["server"])
        self.host, self.port = address.hostname, address.port or 443
        self.tls = ssl.create_default_context(cadata=base64.b64decode(cluster["certificate-authority-data"]).decode())
        with open("/tmp/login.pem", "wb") as file:
            os.chmod("/tmp/login.pem", 0o600)
            for part in ("client-certificate-data", "client-key-data"):
                file.write(base64.b64decode(user[part]) + b"\n")
        self.tls.load_cert_chain("/tmp/login.pem")

    def open(self, path, timeout=20):
        link = http.client.HTTPSConnection(self.host, self.port, timeout=timeout, context=self.tls)
        link.request("GET", path)
        answer = link.getresponse()
        if answer.status != 200:
            text = answer.read(200).decode(errors="replace")
            link.close()
            raise OSError(f"{answer.status} {text}")
        return link, answer

    def get(self, path):
        link, answer = self.open(path)
        try:
            return json.loads(answer.read())
        finally:
            link.close()


things = collections.defaultdict(dict)  # kind -> name -> what matters of it
happened = collections.deque(maxlen=400)
lock = threading.Lock()
numbers = iter(range(1, 1 << 60))


def tell(kind, text, tone="info"):
    if kind == "pod" and "/vpn-test-" in text:  # Six for each test, which has a line of its own
        return
    with lock:
        happened.append({"id": next(numbers), "at": time.time(), "kind": kind, "text": text, "tone": tone})


def condition(item, name):
    return next((c["status"] for c in item.get("status", {}).get("conditions", []) if c["type"] == name), None)


def node(item):
    return {"ready": condition(item, "Ready") == "True", "paused": bool(item["spec"].get("unschedulable"))}


def pod(item):
    status = item.get("status", {})
    containers = status.get("containerStatuses", [])
    waiting = next((c["state"]["waiting"].get("reason") for c in containers if "waiting" in c.get("state", {})), None)
    phase = "Stopping" if item["metadata"].get("deletionTimestamp") else waiting or status.get("phase", "?")
    return {"state": phase, "ready": bool(containers) and all(c.get("ready") for c in containers), "node": item["spec"].get("nodeName", ""),
            "restarts": sum(c.get("restartCount", 0) for c in containers)}


def deployment(item):
    return {"wanted": item["spec"].get("replicas", 1), "there": item.get("status", {}).get("availableReplicas", 0) or 0}


def vpn(item):
    return {"result": item.get("status", {}).get("result", ""), "testing": bool(item.get("status", {}).get("run")), "locked": condition(item, "LockedDown") == "True"}


def budget(item):
    return {"phase": item.get("status", {}).get("phase", ""), "used": item.get("status", {}).get("used", "")}


def service(item):
    return {"missing": sorted(c["type"] for c in item.get("status", {}).get("conditions", []) if c["status"] != "True" and c.get("reason") != "NotInstalled")}


def describe(kind, name, old, new):
    """What a person would say about a change, or nothing if it does not matter."""
    if kind == "node" and old["ready"] != new["ready"]:
        return (f"{name} is ready again", "good") if new["ready"] else (f"Kubernetes on {name} does not answer", "bad")
    if kind == "node" and old["paused"] != new["paused"]:
        return (f"{name} takes no new pods", "warn") if new["paused"] else (f"{name} takes pods again", "good")
    if kind == "deployment" and old != new:
        if old["wanted"] != new["wanted"]:
            return f"{name}: scaled from {old['wanted']} to {new['wanted']}", "warn" if new["wanted"] < old["wanted"] else "info"
        return f"{name}: {new['there']} of {new['wanted']} available", "good" if new["there"] >= new["wanted"] else "bad"
    if kind == "pod" and (old["state"], old["ready"]) != (new["state"], new["ready"]):
        return f"{name}: {new['state']}{', ready' if new['ready'] else ''}", "good" if new["ready"] else "info"
    if kind == "vpn" and old != new:
        space = name.split("/")[0]
        if new["testing"] and not old["testing"]:
            return f"Testing the VPN lockdown of {space}", "info"
        if old["testing"] and not new["testing"]:
            return f"VPN lockdown of {space}: {new['result']}", {"Safe": "good", "Leak": "bad"}.get(new["result"], "warn")
    if kind == "volume" and old["phase"] != new["phase"]:
        return f"Volume {name}: {new['phase']}, {new['used']}", "good" if new["phase"] == "OK" else "bad"
    if kind == "service" and old["missing"] != new["missing"]:
        return (f"{name}: missing {', '.join(new['missing'])}", "bad") if new["missing"] else (f"{name}: set up completely", "good")
    return None


def watch(cluster, kind, path, short):
    """Reads the list once, and then a line for each change."""
    while True:
        try:
            found = cluster.get(path)
            now = {name_of(i): short(i) for i in found["items"]}
            with lock:
                before, things[kind] = things[kind], now
            for name in now:
                if name in before and (said := describe(kind, name, before[name], now[name])):
                    tell(kind, *said)
            version = found["metadata"]["resourceVersion"]
            link, lines = cluster.open(f"{path}?watch=1&allowWatchBookmarks=true&timeoutSeconds=600&resourceVersion={version}", 660)
            try:
                for line in lines:
                    change = json.loads(line)
                    if change["type"] == "ERROR":
                        break
                    if change["type"] == "BOOKMARK":
                        continue
                    name, new = name_of(change["object"]), short(change["object"])
                    with lock:
                        old = things[kind].pop(name, None)
                        if change["type"] != "DELETED":
                            things[kind][name] = new
                    if change["type"] == "DELETED":
                        tell(kind, f"{name}: gone")
                    elif old is None:
                        tell(kind, f"{name}: new")
                    elif said := describe(kind, name, old, new):
                        tell(kind, *said)
            finally:
                link.close()
        except (OSError, ValueError, KeyError, http.client.HTTPException):
            time.sleep(6)


def name_of(item):
    meta = item["metadata"]
    return f"{meta['namespace']}/{meta['name']}" if meta.get("namespace") else meta["name"]


# ------------------------------------------------------------------------------ Alerts
class Alerts:
    def __init__(self, cluster):
        self.cluster, self.state, self.seen = cluster, {"at": 0, "error": "Nothing was read yet"}, 0
        self.queries, self.values = {}, {}
        threading.Thread(target=self.run, daemon=True).start()

    def prometheus(self, path):
        return self.cluster.get(f"{MONITORING}prometheus:9090/proxy/api/v1/{path}")["data"]

    def run(self):
        while True:
            if time.time() - self.seen > LOOKED_AT_LEAST:
                time.sleep(0.5)
                continue
            began = time.time()
            try:
                groups = self.prometheus("rules?type=alert")["groups"]
                rules = {r["name"]: {"hold": r["duration"], "every": g["interval"]} for g in groups for r in g["rules"]}
                pending = [{"name": a["labels"]["alertname"], "labels": a["labels"], "state": a["state"], "since": a["activeAt"]}
                           for g in groups for r in g["rules"] for a in r.get("alerts", [])]
                arrived = [{"name": a["labels"]["alertname"], "labels": a["labels"], "since": a["startsAt"], "fingerprint": a["fingerprint"],
                            "title": a["annotations"].get("title", ""), "quiet": bool(a["status"]["silencedBy"])}
                           for a in self.cluster.get(MONITORING + "alertmanager:9093/proxy/api/v2/alerts")]
                self.state = {"at": time.time(), "error": None, "rules": rules, "prometheus": pending, "arrived": arrived}
            except (OSError, ValueError, KeyError, http.client.HTTPException) as error:
                self.state = {**self.state, "error": f"The monitoring does not answer: {str(error)[:160]}"}
            self.lines()
            time.sleep(max(0.5, LOOK_EVERY - (time.time() - began)))

    def lines(self):
        """The last half hour of what the chosen scenario changes."""
        now = time.time()
        for query, asked in list(self.queries.items()):
            if now - asked > LOOKED_AT_LEAST:
                self.queries.pop(query, None), self.values.pop(query, None)
            elif now - self.values.get(query, {"at": 0})["at"] > 12:
                try:
                    found = self.prometheus("query_range?" + urllib.parse.urlencode({"query": query, "start": now - 1800, "end": now, "step": 15}))["result"]
                    self.values[query] = {"at": now, "points": [[t, float(v)] for t, v in found[0]["values"]] if found else []}
                except (OSError, ValueError, KeyError, http.client.HTTPException):
                    pass


class State(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        address = urllib.parse.urlparse(self.path)
        if address.path != "/state":
            return self.send_error(404)
        alerts.seen = time.time()
        for query in urllib.parse.parse_qs(address.query).get("q", [])[:4]:
            alerts.queries[query] = time.time()
        with lock:
            body = {"now": time.time(), "alerts": alerts.state, "things": {k: dict(v) for k, v in things.items()},
                    "happened": list(happened)[-150:], "lines": {q: v["points"] for q, v in alerts.values.items()}}
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_): pass


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True


if __name__ == "__main__":
    threading.Thread(target=Server(("", 3400), Handrail).serve_forever, daemon=True).start()
    while True:  # A new environment gets its cluster a while after this starts
        try:
            cluster = Cluster()
            break
        except (OSError, KeyError, TypeError, IndexError):
            time.sleep(5)
    alerts = Alerts(cluster)
    for kind, path, short in [("node", "/api/v1/nodes", node), ("pod", "/api/v1/pods", pod), ("deployment", "/apis/apps/v1/deployments", deployment),
                              ("vpn", CUSTOM + "vpnegresses", vpn), ("volume", CUSTOM + "volumebudgets", budget), ("service", CUSTOM + "homeservices", service)]:
        threading.Thread(target=watch, args=(cluster, kind, path, short), daemon=True).start()
    Server(("", 3401), State).serve_forever()
