"""Everything Handrail reaches over the network that is not a machine or Kubernetes.

Taps pass a request on to the real Prometheus, Loki, Alertmanager or Handrail, write down what was asked
and what came back, and can be cut. The edge ends HTTPS as Traefik does. The rest stands in for what is
outside the cluster: Tailscale, GitHub, ntfy, the VM's heartbeat receiver and the vault writer.
"""
import json
import re
import time
import urllib.parse

from . import web


def count_results(body):
    try:
        data = json.loads(body).get("data")
    except (ValueError, AttributeError):
        return None
    if isinstance(data, dict) and isinstance(data.get("result"), list):
        return len(data["result"])
    return None


class Tap:
    """Passes on to one real service, under the name it has in the cluster."""

    def __init__(self, world, name, host, port, optional=False):
        self.world, self.name, self.host, self.port, self.optional = world, name, host, port, optional
        self.asked = []

    def app(self, request):
        if self.name in self.world.cut:
            return web.Response(503, f"{self.name} was cut off by the scenario")
        entry = {"at": time.time(), "to": self.name, "method": request.method, "path": request.path, "query": request.query.get("query"),
                 "agent": request.headers.get("User-Agent", "")}
        if request.method == "POST" and request.body[:1] in (b"{", b"["):
            entry["body"] = request.body.decode(errors="replace")[:4000]
        try:
            answer = web.forward(request, self.host, self.port)
        except OSError as error:
            if not self.optional:
                entry.update(status=502, error=repr(error))
                self.keep(entry)
                return web.Response(502, f"{self.name} does not answer")
            # Not part of this stack: it has nothing, which is what it would say with no logs at all
            entry.update(status=200, results=0, absent=True)
            self.keep(entry)
            kind = "streams" if request.path.endswith("query_range") else "vector"
            return web.as_json({"status": "success", "data": {"resultType": kind, "result": []}})
        entry.update(status=answer.status, results=count_results(answer.body))
        if answer.status >= 400:
            entry["error"] = answer.body.decode(errors="replace")[:500]
        self.keep(entry)
        return answer

    def keep(self, entry):
        with self.world.lock:
            self.asked.append(entry)
            del self.asked[:-5000]


def edge(world):
    """HTTPS in front of Handrail, as Traefik in the cluster. Writes access lines in Traefik's format."""
    def answer(request):
        started = time.time()
        extra = {"X-Forwarded-Proto": "https", "X-Forwarded-For": request.client, "X-Forwarded-Host": request.headers.get("Host", ""),
                 "X-Real-Ip": request.client, "Connection": "close"}
        try:
            reply = web.forward(request, "handrail", 3000, extra=extra, timeout=120)
        except OSError:
            reply = web.Response(502, "Bad Gateway")
        if world.logs:
            world.logs.access(client=request.client, host=request.host or "handrail", method=request.method, path=request.path,
                              status=reply.status, started=started)
        return reply
    return answer


def webhook(world):
    """The service of Handrail inside the cluster, which Alertmanager posts to."""
    def answer(request):
        if "handrail-webhook" in world.cut:
            return web.Response(503, "cut off by the scenario")
        try:
            reply = web.forward(request, "handrail", 3000, timeout=20)
        except OSError:
            reply = web.Response(502, "Handrail does not answer")
        if request.path.startswith("/hooks/"):
            try:
                alerts = [(alert["labels"].get("alertname"), alert["status"]) for alert in json.loads(request.body).get("alerts", [])]
            except ValueError:
                alerts = []
            world.emit("webhook", status=reply.status, alerts=alerts)
        return reply
    return answer


def ntfy(world):
    def answer(request):
        try:
            message = json.loads(request.body)
        except ValueError:
            message = {}
        names = [(alert["labels"].get("alertname"), alert["status"]) for alert in message.get("alerts", [])] if isinstance(message, dict) else []
        world.emit("phone", path=request.target, alerts=names, title=message.get("title") if isinstance(message, dict) else None,
                   authorized=bool(request.bearer()))
        return web.as_json({"id": "sim", "time": int(time.time())})
    return answer


def heartbeat(world):
    def answer(request):
        if "heartbeat" in world.cut or not world.machines["vm"].answers():
            return web.Response(503, "The VM does not listen")
        world.facts.setdefault("heartbeats", []).append(time.time())
        del world.facts["heartbeats"][:-500]
        return web.Response(200, "ok")
    return answer


# ----------------------------------------------------------------------------------------------------------------------
# Outside the cluster
# ----------------------------------------------------------------------------------------------------------------------
def tailscale(world, request):
    path = request.path.removeprefix("/api/v2/")
    if path == "oauth/token":
        form = request.form()
        if form.get("client_id") != world.settings.get("tailscale_id") or form.get("client_secret") != world.settings.get("tailscale_secret"):
            return web.as_json({"message": "invalid client"}, 401)
        world.settings["tailscale_token"] = "tskey-api-sim-" + str(int(time.time()))
        return web.as_json({"access_token": world.settings["tailscale_token"], "token_type": "Bearer", "expires_in": 3600})
    if request.bearer() != world.settings.get("tailscale_token"):
        return web.as_json({"message": "unauthorized"}, 401)
    world.emit("tailscale", method=request.method, path=path)
    if path == "tailnet/-/devices":
        return web.as_json({"devices": [device for device in world.devices if not device.get("removed")]})
    if path == "tailnet/-/users":
        return web.as_json({"users": world.people})
    if path == "tailnet/-/keys" and request.method == "POST":
        key = "tskey-auth-sim" + str(int(time.time())) + "-NOTAREALKEY"
        world.facts.setdefault("tailscale_keys", []).append({"key": key, "asked": request.json()})
        return web.as_json({"id": "k" + str(len(world.facts["tailscale_keys"])), "key": key})
    found = re.fullmatch(r"device/([^/]+)(/expire)?", path)
    if found:
        device = next((device for device in world.devices if device["nodeId"] == found.group(1) and not device.get("removed")), None)
        if not device:
            return web.as_json({"message": "no such device"}, 404)
        if found.group(2) and request.method == "POST":
            device.update(expired=True, online=False)
        elif request.method == "DELETE":
            device.update(removed=True, online=False)
        else:
            return web.as_json(device)
        world.emit("device_changed", device=device["hostname"], address=device["addresses"][0], expired=device["expired"], removed=bool(device.get("removed")))
        return web.as_json({})
    found = re.fullmatch(r"users/([^/]+)/(suspend|restore)", path)
    if found and request.method == "POST":
        person = next((person for person in world.people if person["id"] == urllib.parse.unquote(found.group(1))), None)
        if not person:
            return web.as_json({"message": "no such user"}, 404)
        person["status"] = "suspended" if found.group(2) == "suspend" else "active"
        world.emit("person_changed", person=person["loginName"], status=person["status"])
        return web.as_json({})
    return web.as_json({"message": "not found"}, 404)


def github(world, request):
    world.emit("github", method=request.method, path=request.target, quiet=True)
    answer = world.facts.get("github", {}).get(request.path)
    if answer is None:
        return web.as_json({"message": "Not Found"}, 404)
    return web.as_json(answer)


def vault_writer(world):
    """The small service that Handrail gives a new key to. It takes a value for a known item, and never tells one."""
    def answer(request):
        found = re.fullmatch(r"/items/([a-z0-9-]+)", request.path)
        if "vault" in world.cut:
            return web.Response(503, "Vaultwarden does not answer")
        if request.method != "POST" or not found:
            return web.as_json({"error": "This service only takes new values"}, 405)
        item = found.group(1)
        if item not in world.settings["handrail"]["keys"]["items"]:
            return web.as_json({"error": "That item cannot be written from here"}, 403)
        try:
            body = request.json()
        except ValueError:
            return web.as_json({"error": "Not JSON"}, 400)
        if not isinstance(body.get("password"), str) or not body["password"]:
            return web.as_json({"error": "No value"}, 422)
        # The value itself is kept only to compare it later, and is never printed
        world.facts.setdefault("vault", {})[item] = {"password": body["password"], "username": body.get("username"), "at": time.time()}
        world.emit("vault_write", item=item, fields=sorted(body))
        return web.as_json({"item": item, "saved": True})
    return answer


def outside(world):
    """Port 443: Kubernetes, and the two APIs on the internet, by the name that was asked for."""
    def answer(request):
        if request.host == "api.tailscale.com":
            return tailscale(world, request)
        if request.host == "api.github.com":
            if "github" in world.cut:
                return web.Response(503, "GitHub does not answer")
            return github(world, request)
        return world.kube.app(request)
    return answer
