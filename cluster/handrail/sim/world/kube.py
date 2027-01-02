"""A Kubernetes API that is good enough for kubectl and for Handrail's own reads.

It keeps objects, answers discovery, lists, watches, patches and deletes, and tells the rest of the
simulator about every change. What reacts to a change, as the controllers of a real cluster do, is in
controller.py.
"""
import copy
import json
import threading
import time
import uuid

from . import web

# group, version, plural, kind, namespaced, short names, subresources
RESOURCES = [
    ("", "v1", "nodes", "Node", False, ["no"], ["status"]),
    ("", "v1", "namespaces", "Namespace", False, ["ns"], []),
    ("", "v1", "pods", "Pod", True, ["po"], ["status"]),
    ("", "v1", "persistentvolumeclaims", "PersistentVolumeClaim", True, ["pvc"], []),
    ("apps", "v1", "deployments", "Deployment", True, ["deploy"], ["status", "scale"]),
    ("apps", "v1", "statefulsets", "StatefulSet", True, ["sts"], ["status", "scale"]),
    ("apps", "v1", "daemonsets", "DaemonSet", True, ["ds"], ["status"]),
    ("batch", "v1", "cronjobs", "CronJob", True, ["cj"], ["status"]),
    ("batch", "v1", "jobs", "Job", True, [], ["status"]),
    ("external-secrets.io", "v1", "externalsecrets", "ExternalSecret", True, ["es"], ["status"]),
    ("cert-manager.io", "v1", "certificates", "Certificate", True, ["cert", "certs"], ["status"]),
    ("helm.toolkit.fluxcd.io", "v2", "helmreleases", "HelmRelease", True, ["hr"], ["status"]),
    ("source.toolkit.fluxcd.io", "v1", "gitrepositories", "GitRepository", True, ["gitrepo"], ["status"]),
    ("argoproj.io", "v1alpha1", "workflows", "Workflow", True, ["wf"], []),
    ("argoproj.io", "v1alpha1", "cronworkflows", "CronWorkflow", True, ["cwf", "cronwf"], []),
    ("homecloud.internal", "v1alpha1", "homeservices", "HomeService", True, [], ["status"]),
    ("homecloud.internal", "v1alpha1", "expiringcredentials", "ExpiringCredential", True, [], ["status"]),
    ("homecloud.internal", "v1alpha1", "maintenancewindows", "MaintenanceWindow", False, [], ["status"]),
    ("homecloud.internal", "v1alpha1", "volumebudgets", "VolumeBudget", True, [], ["status"]),
    ("homecloud.internal", "v1alpha1", "vpnegresses", "VpnEgress", True, [], ["status"]),
]
VERBS = ["create", "delete", "get", "list", "patch", "update", "watch"]


def stamp(at=None):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() if at is None else at))


def parse_time(text):
    import calendar
    return calendar.timegm(time.strptime(text[:19], "%Y-%m-%dT%H:%M:%S")) if text else None


def merge(target, patch):
    """A JSON merge patch. A strategic one for what kubectl sends here is the same."""
    if not isinstance(patch, dict) or not isinstance(target, dict):
        return copy.deepcopy(patch)
    result = dict(target)
    for key, value in patch.items():
        if key.startswith("$"):
            continue
        if value is None:
            result.pop(key, None)
        else:
            result[key] = merge(result.get(key), value)
    return result


def condition(item, kind):
    for found in (item.get("status") or {}).get("conditions") or []:
        if found.get("type") == kind:
            return found
    return None


def set_condition(item, kind, status, reason="", message="", at=None):
    conditions = item.setdefault("status", {}).setdefault("conditions", [])
    found = condition(item, kind)
    entry = {"type": kind, "status": status, "reason": reason, "message": message, "lastTransitionTime": stamp(at)}
    if found:
        if found.get("status") == status:
            entry["lastTransitionTime"] = found.get("lastTransitionTime", entry["lastTransitionTime"])
        found.clear()
        found.update(entry)
    else:
        conditions.append(entry)


class Kind:
    def __init__(self, group, version, plural, kind, namespaced, short, subresources):
        self.group, self.version, self.plural, self.kind = group, version, plural, kind
        self.namespaced, self.short, self.subresources = namespaced, short, subresources
        self.api_version = f"{group}/{version}" if group else version
        self.base = f"/apis/{group}/{version}" if group else f"/api/{version}"
        self.singular = kind.lower()


KINDS = {entry[2]: Kind(*entry) for entry in RESOURCES}
BY_KIND = {kind.kind: kind for kind in KINDS.values()}


class Kube:
    def __init__(self, world):
        self.world = world
        # The same lock as the rest of the simulator, so that the two never wait for each other
        self.lock = world.lock
        self.changed = threading.Condition(self.lock)
        self.objects = {plural: {} for plural in KINDS}
        self.version = 1000
        self.events = []  # (version, type, plural, object)
        self.token = ""
        # Set by a fault: the API server is gone
        self.down = False
        # The reactions, set by controller.py: called after every change
        self.after = []

    # ---- the store ----
    def get(self, plural, name, namespace=None):
        with self.lock:
            found = self.objects[plural].get((namespace or "", name))
            return copy.deepcopy(found) if found else None

    def list(self, plural, namespace=None, labels=None, where=None):
        with self.lock:
            found = [copy.deepcopy(item) for (space, _), item in sorted(self.objects[plural].items())
                     if namespace in (None, "", space)]
        if labels:
            found = [item for item in found if match_labels(item, labels)]
        if where:
            found = [item for item in found if where(item)]
        return found

    def put(self, plural, item, by="sim", at=None):
        """Creates or replaces. Returns what was kept."""
        kind = KINDS[plural]
        item = copy.deepcopy(item)
        meta = item.setdefault("metadata", {})
        key = (meta.get("namespace", "") if kind.namespaced else "", meta["name"])
        with self.lock:
            old = self.objects[plural].get(key)
            self.version += 1
            item["apiVersion"], item["kind"] = kind.api_version, kind.kind
            meta["resourceVersion"] = str(self.version)
            if old:
                meta["uid"] = old["metadata"]["uid"]
                meta["creationTimestamp"] = old["metadata"]["creationTimestamp"]
                generation = old["metadata"].get("generation", 1)
                meta["generation"] = generation + 1 if old.get("spec") != item.get("spec") else generation
            else:
                meta.setdefault("uid", str(uuid.uuid4()))
                meta.setdefault("creationTimestamp", stamp(at))
                meta.setdefault("generation", 1)
            self.objects[plural][key] = item
            self.events.append((self.version, "MODIFIED" if old else "ADDED", plural, copy.deepcopy(item)))
            del self.events[:-4000]
            self.changed.notify_all()
        self.tell("MODIFIED" if old else "ADDED", plural, old, item, by)
        return copy.deepcopy(item)

    def change(self, plural, name, namespace, work, by="sim"):
        """Reads, lets work(item) change it, and writes it back. Nothing if it is not there."""
        with self.lock:
            item = self.get(plural, name, namespace)
            if item is None:
                return None
            before = json.dumps(item, sort_keys=True)
            work(item)
            if json.dumps(item, sort_keys=True) == before:
                return item
            return self.put(plural, item, by=by)

    def delete(self, plural, name, namespace=None, by="sim"):
        with self.lock:
            old = self.objects[plural].pop((namespace or "", name), None)
            if not old:
                return None
            self.version += 1
            old["metadata"]["resourceVersion"] = str(self.version)
            self.events.append((self.version, "DELETED", plural, copy.deepcopy(old)))
            self.changed.notify_all()
        self.tell("DELETED", plural, old, None, by)
        return old

    def tell(self, verb, plural, old, new, by):
        item = new or old
        self.world.emit("kube", verb=verb, plural=plural, namespace=item["metadata"].get("namespace", ""),
                        name=item["metadata"]["name"], by=by, quiet=by == "sim")
        for reaction in list(self.after):
            try:
                reaction(verb, plural, old, new, by)
            except Exception:  # noqa: BLE001
                import traceback
                traceback.print_exc()

    # ---- the API ----
    def app(self, request):
        path = request.path.rstrip("/") or "/"
        if self.down:
            return web.Response(503, "the server is currently unable to handle the request")
        if path in ("/livez", "/readyz", "/healthz"):
            return web.Response(200, "ok")
        if request.bearer() != self.token:
            return status(401, "Unauthorized", "Unauthorized")
        if path == "/version":
            return web.as_json({"major": "1", "minor": "37", "gitVersion": "v1.37.4+sim", "platform": "linux/arm64"})
        answer = self.discovery(path)
        if answer:
            return answer
        route = parse(path)
        if not route:
            return status(404, "NotFound", f"the server could not find the requested resource ({path})")
        kind, namespace, name, sub = route
        if sub and sub not in kind.subresources:
            return status(404, "NotFound", "the server could not find the requested resource")
        self.world.emit("kube_request", method=request.method, path=request.target, agent=request.headers.get("User-Agent", ""),
                        body=request.body.decode(errors="replace")[:4000], quiet=request.method == "GET")
        by = "kubectl" if "kubectl" in request.headers.get("User-Agent", "") else "api"
        method = request.method
        if method == "GET" and name is None:
            return self.watch(request, kind, namespace) if request.query.get("watch") in ("true", "1") else self.listing(request, kind, namespace)
        if method == "GET":
            item = self.get(kind.plural, name, namespace)
            if not item:
                return missing(kind, name)
            return web.as_json(scale_of(item) if sub == "scale" else item)
        if method == "POST" and name is None:
            return self.create(request, kind, namespace, by)
        if method in ("PATCH", "PUT") and name:
            return self.update(request, kind, namespace, name, sub, by)
        if method == "DELETE" and name:
            old = self.delete(kind.plural, name, namespace, by=by)
            if not old:
                return missing(kind, name)
            return web.as_json({"kind": "Status", "apiVersion": "v1", "metadata": {}, "status": "Success",
                                "details": {"name": name, "group": kind.group, "kind": kind.plural, "uid": old["metadata"]["uid"]}})
        return status(405, "MethodNotAllowed", "the server does not allow this method on the requested resource")

    def listing(self, request, kind, namespace):
        with self.lock:
            version = self.version
            items = self.list(kind.plural, namespace, request.query.get("labelSelector"))
        items = [item for item in items if match_fields(item, request.query.get("fieldSelector"))]
        return web.as_json({"kind": kind.kind + "List", "apiVersion": kind.api_version,
                            "metadata": {"resourceVersion": str(version)}, "items": items})

    def watch(self, request, kind, namespace):
        query = request.query
        wanted = lambda item: (namespace in (None, "", item["metadata"].get("namespace", "")) and  # noqa: E731
                               match_labels(item, query.get("labelSelector")) and match_fields(item, query.get("fieldSelector")))
        send = request.stream()
        line = lambda verb, item: send(json.dumps({"type": verb, "object": item}) + "\n")  # noqa: E731
        with self.lock:
            since = int(query.get("resourceVersion") or 0) or self.version
            if query.get("sendInitialEvents") == "true":
                for item in self.list(kind.plural, namespace):
                    if wanted(item):
                        line("ADDED", item)
                since = self.version
                line("BOOKMARK", {"kind": kind.kind, "apiVersion": kind.api_version,
                                  "metadata": {"resourceVersion": str(since), "annotations": {"k8s.io/initial-events-end": "true"}}})
        deadline = time.time() + min(int(query.get("timeoutSeconds") or 300), 600)
        try:
            while time.time() < deadline and not self.down:
                with self.lock:
                    fresh = [event for event in self.events if event[0] > since and event[2] == kind.plural]
                    if not fresh:
                        self.changed.wait(timeout=2)
                        continue
                    since = fresh[-1][0]
                for _, verb, _, item in fresh:
                    if wanted(item):
                        line(verb, item)
        except OSError:
            pass
        return web.STREAMED

    def create(self, request, kind, namespace, by):
        try:
            item = self.from_protobuf(kind, request.body) if request.body.startswith(b"k8s\0") else request.json()
        except (ValueError, IndexError):
            return status(400, "BadRequest", "the body is neither JSON nor a Job")
        if item.get("kind") != kind.kind:
            return status(400, "BadRequest", f"{item.get('kind')} was sent to {kind.plural}")
        meta = item.setdefault("metadata", {})
        if kind.namespaced:
            meta["namespace"] = namespace or meta.get("namespace") or "default"
        else:
            meta.pop("namespace", None)
        if not meta.get("name") and meta.get("generateName"):
            meta["name"] = meta["generateName"] + uuid.uuid4().hex[:5]
        if not meta.get("name"):
            return status(422, "Invalid", "metadata.name: Required value")
        refused = self.world.admit(kind, item) if hasattr(self.world, "admit") else None
        if refused:
            return status(422, "Invalid", refused)
        if self.get(kind.plural, meta["name"], meta.get("namespace")):
            return status(409, "AlreadyExists", f'{kind.plural} "{meta["name"]}" already exists')
        return web.as_json(self.put(kind.plural, item, by=by), 201)

    def from_protobuf(self, kind, body):
        """"kubectl create job --from" sends protobuf. Its name is in there, and its spec is that of the CronJob."""
        if kind.kind != "Job":
            raise ValueError("only a Job is read from protobuf")
        meta = fields(fields(fields(body[4:])[2][0])[1][0])
        owner = fields(meta[13][0])
        namespace = meta[3][0].decode()
        cron = self.get("cronjobs", owner[3][0].decode(), namespace)
        if not cron:
            raise ValueError("it is not from a CronJob")
        entry = {"apiVersion": "batch/v1", "kind": "CronJob", "name": cron["metadata"]["name"], "uid": cron["metadata"]["uid"], "controller": True}
        notes = {pair[1][0].decode(): pair[2][0].decode() for pair in map(fields, meta.get(12, []))}
        return {"kind": "Job", "metadata": {"name": meta[1][0].decode(), "namespace": namespace, "annotations": notes, "ownerReferences": [entry]},
                "spec": cron["spec"]["jobTemplate"]["spec"]}

    def update(self, request, kind, namespace, name, sub, by):
        with self.lock:
            item = self.get(kind.plural, name, namespace)
            if not item:
                return missing(kind, name)
            try:
                body = request.json()
            except ValueError:
                return status(400, "BadRequest", "the body is not JSON")
            if sub == "scale":
                replicas = (body.get("spec") or {}).get("replicas")
                if not isinstance(replicas, int) or replicas < 0:
                    return status(422, "Invalid", "spec.replicas: Invalid value")
                item["spec"]["replicas"] = replicas
                return web.as_json(scale_of(self.put(kind.plural, item, by=by)))
            if request.method == "PUT":
                changed = body
                changed.setdefault("metadata", {})["name"] = name
            elif "json-patch" in (request.headers.get("Content-Type") or ""):
                changed = json_patch(item, body)
            else:
                changed = merge(item, body)
            if sub == "status":
                # Only the status changes through here
                changed = dict(item, status=changed.get("status") or {})
            changed["metadata"]["name"] = name
            if kind.namespaced:
                changed["metadata"]["namespace"] = namespace
            return web.as_json(self.put(kind.plural, changed, by=by))

    # ---- discovery ----
    def discovery(self, path):
        groups = {}
        for kind in KINDS.values():
            groups.setdefault(kind.group, kind.version)
        if path == "/api":
            return web.as_json({"kind": "APIVersions", "versions": ["v1"], "serverAddressByClientCIDRs": []})
        if path == "/apis":
            return web.as_json({"kind": "APIGroupList", "apiVersion": "v1",
                                "groups": [group_of(name, version) for name, version in groups.items() if name]})
        if path.startswith("/apis/") and path.count("/") == 2 and path.split("/")[2] in groups:
            name = path.split("/")[2]
            return web.as_json(dict(group_of(name, groups[name]), kind="APIGroup", apiVersion="v1"))
        for name, version in groups.items():
            if path == (f"/apis/{name}/{version}" if name else f"/api/{version}"):
                return web.as_json({"kind": "APIResourceList", "apiVersion": "v1",
                                    "groupVersion": f"{name}/{version}" if name else version, "resources": resources_of(name)})
        if path == "/openapi/v3":
            return web.as_json({"paths": {(f"apis/{name}/{version}" if name else f"api/{version}"):
                                          {"serverRelativeURL": f"/openapi/v3/{'apis/' + name if name else 'api'}/{version}?hash=sim"}
                                          for name, version in groups.items()}})
        if path.startswith("/openapi/v3/"):
            rest = path.removeprefix("/openapi/v3/").split("/")
            name = rest[1] if rest[0] == "apis" and len(rest) == 3 else ""
            if name in groups:
                return web.as_json(openapi_of(name))
        if path.startswith("/openapi/"):
            return status(404, "NotFound", "the server could not find the requested resource")
        return None


def fields(data):
    """The fields of one protobuf message, by number: bytes, or an int."""
    found, at = {}, 0

    def varint():
        nonlocal at
        value = shift = 0
        while True:
            byte = data[at]
            at += 1
            value |= (byte & 127) << shift
            shift += 7
            if byte < 128:
                return value
    while at < len(data):
        key = varint()
        if key & 7 == 0:
            value = varint()
        elif key & 7 == 2:
            length = varint()
            value, at = data[at:at + length], at + length
        else:
            width = {1: 8, 5: 4}.get(key & 7)
            if not width:
                raise ValueError("not protobuf")
            value, at = data[at:at + width], at + width
        found.setdefault(key >> 3, []).append(value)
    return found


def parse(path):
    """(kind, namespace, name, subresource) for the path of a resource."""
    parts = path.strip("/").split("/")
    if parts[:2] == ["api", "v1"]:
        rest = parts[2:]
    elif parts[0] == "apis" and len(parts) >= 3:
        rest = parts[3:]
    else:
        return None
    namespace = None
    if len(rest) >= 3 and rest[0] == "namespaces":
        namespace, rest = rest[1], rest[2:]
    if not rest or rest[0] not in KINDS or len(rest) > 3:
        return None
    kind = KINDS[rest[0]]
    prefix = parts[:2] if parts[0] == "api" else parts[:3]
    if "/" + "/".join(prefix) != kind.base:
        return None
    return kind, namespace, rest[1] if len(rest) > 1 else None, rest[2] if len(rest) > 2 else None


def status(code, reason, message):
    return web.as_json({"kind": "Status", "apiVersion": "v1", "metadata": {}, "status": "Failure",
                        "message": message, "reason": reason, "code": code}, code)


def missing(kind, name):
    group = f".{kind.group}" if kind.group else ""
    answer = status(404, "NotFound", f'{kind.plural}{group} "{name}" not found')
    return answer


def scale_of(item):
    meta = item["metadata"]
    return {"kind": "Scale", "apiVersion": "autoscaling/v1",
            "metadata": {"name": meta["name"], "namespace": meta.get("namespace"), "uid": meta["uid"],
                         "resourceVersion": meta["resourceVersion"], "creationTimestamp": meta["creationTimestamp"]},
            "spec": {"replicas": (item.get("spec") or {}).get("replicas", 0)},
            "status": {"replicas": (item.get("status") or {}).get("replicas", 0),
                       "selector": ",".join(f"{key}={value}" for key, value in ((item.get("spec") or {}).get("selector") or {}).get("matchLabels", {}).items())}}


def group_of(name, version):
    chosen = {"groupVersion": f"{name}/{version}", "version": version}
    return {"name": name, "versions": [chosen], "preferredVersion": chosen}


def resources_of(group):
    found = []
    for kind in KINDS.values():
        if kind.group != group:
            continue
        found.append({"name": kind.plural, "singularName": kind.singular, "namespaced": kind.namespaced, "kind": kind.kind,
                      "verbs": VERBS, "shortNames": kind.short})
        for sub in kind.subresources:
            entry = {"name": f"{kind.plural}/{sub}", "singularName": "", "namespaced": kind.namespaced, "kind": kind.kind,
                     "verbs": ["get", "patch", "update"]}
            if sub == "scale":
                entry.update(group="autoscaling", version="v1", kind="Scale")
            found.append(entry)
    return found


def openapi_of(group):
    """Only what kubectl looks for: that these resources take the fieldValidation parameter."""
    paths = {}
    for kind in KINDS.values():
        if kind.group != group:
            continue
        gvk = {"group": kind.group, "version": kind.version, "kind": kind.kind}
        parameters = [{"name": "fieldValidation", "in": "query", "schema": {"type": "string", "uniqueItems": True}},
                      {"name": "fieldManager", "in": "query", "schema": {"type": "string", "uniqueItems": True}}]
        operation = lambda verb: {"operationId": f"{verb}{kind.kind}", "parameters": parameters,  # noqa: E731
                                  "responses": {"200": {"description": "OK"}}, "x-kubernetes-group-version-kind": gvk,
                                  "x-kubernetes-action": verb}
        middle = "/namespaces/{namespace}" if kind.namespaced else ""
        paths[f"{kind.base}{middle}/{kind.plural}"] = {"post": operation("post"), "get": dict(operation("list"), parameters=[])}
        paths[f"{kind.base}{middle}/{kind.plural}/{{name}}"] = {"patch": operation("patch"), "put": operation("put")}
    return {"openapi": "3.0.0", "info": {"title": "Kubernetes", "version": "v1.37.4+sim"}, "paths": paths, "components": {"schemas": {}}}


def match_labels(item, selector):
    if not selector:
        return True
    labels = (item.get("metadata") or {}).get("labels") or {}
    for part in split_selector(selector):
        part = part.strip()
        if " in " in part or " notin " in part:
            key, word, rest = part.partition(" notin " if " notin " in part else " in ")
            values = {value.strip() for value in rest.strip(" ()").split(",")}
            inside = labels.get(key.strip()) in values
            if inside != (word.strip() == "in"):
                return False
        elif "!=" in part:
            key, _, value = part.partition("!=")
            if labels.get(key.strip()) == value.strip():
                return False
        elif "=" in part:
            key, _, value = part.partition("=")
            if labels.get(key.strip()) != value.lstrip("=").strip():
                return False
        elif part.startswith("!"):
            if part[1:] in labels:
                return False
        elif part not in labels:
            return False
    return True


def split_selector(selector):
    parts, depth, now = [], 0, ""
    for letter in selector:
        depth += (letter == "(") - (letter == ")")
        if letter == "," and depth == 0:
            parts.append(now)
            now = ""
        else:
            now += letter
    return [part for part in parts + [now] if part.strip()]


def match_fields(item, selector):
    if not selector:
        return True
    for part in selector.split(","):
        negative = "!=" in part
        key, _, value = part.partition("!=" if negative else "=")
        found = item
        for step in key.strip().split("."):
            found = found.get(step) if isinstance(found, dict) else None
        if (str(found if found is not None else "") == value.lstrip("=")) == negative:
            return False
    return True


def json_patch(item, operations):
    changed = copy.deepcopy(item)
    for operation in operations:
        steps = [step.replace("~1", "/").replace("~0", "~") for step in operation["path"].strip("/").split("/")]
        target = changed
        for step in steps[:-1]:
            target = target[int(step)] if isinstance(target, list) else target.setdefault(step, {})
        last = steps[-1]
        if operation["op"] == "remove":
            target.pop(int(last) if isinstance(target, list) else last, None)
        elif isinstance(target, list):
            target.insert(len(target) if last == "-" else int(last), operation["value"])
        else:
            target[last] = operation["value"]
    return changed
