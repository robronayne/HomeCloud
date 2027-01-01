"""Metrics that are computed from the objects in Kubernetes, so that the two never disagree.

kube-state-metrics, cAdvisor of the kubelet, cert-manager and homecloud-operator. sync() is called after
every change of an object. "since" dates a change back, which is how a scenario begins in the past.
"""
import hashlib
import re
import time

from .baseline import NODES, POD_JOBS
from .kube import condition, parse_time
from .model import Counter, Series

RUNBOOK_URL = "https://github.com/robronayne/HomeCloud/blob/main/"
CUSTOM = {"customresource_group": "argoproj.io", "customresource_kind": "CronWorkflow", "customresource_version": "v1alpha1"}
SECRET = {"customresource_group": "external-secrets.io", "customresource_kind": "ExternalSecret", "customresource_version": "v1"}


def seed(text):
    return int(hashlib.md5(text.encode()).hexdigest()[:4], 16) / 65535


def quantity(text):
    """Bytes of a Kubernetes quantity such as 3Gi."""
    found = re.fullmatch(r"(\d+(?:\.\d+)?)([KMGT]i?)?", str(text))
    if not found:
        return None
    units = {None: 1, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "Ki": 2 ** 10, "Mi": 2 ** 20, "Gi": 2 ** 30, "Ti": 2 ** 40}
    return float(found.group(1)) * units[found.group(2)]


def duration(text):
    found = re.fullmatch(r"(\d+)([smhd])", str(text))
    return int(found.group(1)) * {"s": 1, "m": 60, "h": 3600, "d": 86400}[found.group(2)] if found else 0


def true(item, kind):
    found = condition(item, kind)
    return bool(found and found.get("status") == "True")


def kube_state_metrics(kube):
    out = []
    add = lambda metric, value, /, **labels: out.append((metric, labels, value))  # noqa: E731
    for node in kube.list("nodes"):
        name = node["metadata"]["name"]
        info = node["status"].get("nodeInfo", {})
        add("kube_node_info", 1, node=name, kernel_version=info.get("kernelVersion", ""), os_image=info.get("osImage", ""),
            kubelet_version=info.get("kubeletVersion", ""), container_runtime_version=info.get("containerRuntimeVersion", ""),
            internal_ip=node["status"]["addresses"][0]["address"])
        add("kube_node_spec_unschedulable", int(bool(node.get("spec", {}).get("unschedulable"))), node=name)
        ready = (condition(node, "Ready") or {}).get("status", "Unknown").lower()
        for state in ("true", "false", "unknown"):
            add("kube_node_status_condition", int(ready == state), node=name, condition="Ready", status=state)
    for item in kube.list("deployments"):
        labels = {"namespace": item["metadata"]["namespace"], "deployment": item["metadata"]["name"]}
        status = item.get("status") or {}
        add("kube_deployment_spec_replicas", item["spec"].get("replicas", 1), **labels)
        add("kube_deployment_status_replicas", status.get("replicas", 0), **labels)
        add("kube_deployment_status_replicas_available", status.get("availableReplicas", 0), **labels)
    for item in kube.list("daemonsets"):
        labels = {"namespace": item["metadata"]["namespace"], "daemonset": item["metadata"]["name"]}
        add("kube_daemonset_status_desired_number_scheduled", item["status"].get("desiredNumberScheduled", 0), **labels)
        add("kube_daemonset_status_number_ready", item["status"].get("numberReady", 0), **labels)
    for pod in kube.list("pods"):
        meta, status = pod["metadata"], pod.get("status") or {}
        labels = {"namespace": meta["namespace"], "pod": meta["name"], "uid": meta["uid"]}
        owner = (meta.get("ownerReferences") or [{}])[0]
        add("kube_pod_info", 1, **labels, node=pod["spec"].get("nodeName", ""), host_ip=status.get("hostIP", ""), pod_ip=status.get("podIP", ""),
            created_by_kind=owner.get("kind", ""), created_by_name=owner.get("name", ""))
        add("kube_pod_created", parse_time(meta["creationTimestamp"]), **labels)
        for phase in ("Pending", "Succeeded", "Failed", "Unknown", "Running"):
            add("kube_pod_status_phase", int(status.get("phase") == phase), **labels, phase=phase)
        ready = (condition(pod, "Ready") or {}).get("status", "Unknown").lower()
        for state in ("true", "false", "unknown"):
            add("kube_pod_status_ready", int(ready == state), **labels, condition=state)
        for container in status.get("containerStatuses") or []:
            inside = dict(labels, container=container["name"])
            add("kube_pod_container_status_restarts_total", container.get("restartCount", 0), **inside)
            waiting = (container.get("state") or {}).get("waiting")
            if waiting:
                add("kube_pod_container_status_waiting_reason", 1, **inside, reason=waiting.get("reason", ""))
            last = (container.get("lastState") or {}).get("terminated")
            if last:
                add("kube_pod_container_status_last_terminated_reason", 1, **inside, reason=last.get("reason", ""))
    for item in kube.list("cronjobs"):
        labels = {"namespace": item["metadata"]["namespace"], "cronjob": item["metadata"]["name"]}
        status = item.get("status") or {}
        if status.get("lastScheduleTime"):
            add("kube_cronjob_status_last_schedule_time", parse_time(status["lastScheduleTime"]), **labels)
        if status.get("lastSuccessfulTime"):
            add("kube_cronjob_status_last_successful_time", parse_time(status["lastSuccessfulTime"]), **labels)
    for item in kube.list("jobs"):
        labels = {"namespace": item["metadata"]["namespace"], "job_name": item["metadata"]["name"]}
        status = item.get("status") or {}
        if status.get("startTime"):
            add("kube_job_status_start_time", parse_time(status["startTime"]), **labels)
        failed = (condition(item, "Failed") or {}).get("status", "False").lower()
        for state in ("true", "false", "unknown"):
            add("kube_job_failed", int(failed == state), **labels, condition=state)
    for item in kube.list("persistentvolumeclaims"):
        size = quantity(item["spec"]["resources"]["requests"]["storage"])
        add("kube_persistentvolumeclaim_resource_requests_storage_bytes", size, namespace=item["metadata"]["namespace"], persistentvolumeclaim=item["metadata"]["name"])
    for item in kube.list("cronworkflows"):
        labels = dict(CUSTOM, name=item["metadata"]["name"], namespace=item["metadata"]["namespace"])
        status = item.get("status") or {}
        if status.get("lastScheduledTime"):
            add("argo_cronworkflow_last_scheduled_time", parse_time(status["lastScheduledTime"]), **labels)
        add("argo_cronworkflow_succeeded", status.get("succeeded") or 0, **labels)
        add("argo_cronworkflow_failed", status.get("failed") or 0, **labels)
    for item in kube.list("externalsecrets"):
        for found in (item.get("status") or {}).get("conditions") or []:
            add("externalsecret_condition", int(found.get("status") == "True"), **SECRET, name=item["metadata"]["name"], namespace=item["metadata"]["namespace"], type=found["type"])
    return out


def operator(kube):
    """As Collect in cluster/operator/internal/controller/metrics.go."""
    out = []
    add = lambda metric, value, /, **labels: out.append(("homecloud_" + metric, labels, value))  # noqa: E731
    for item in kube.list("expiringcredentials"):
        spec, status = item["spec"], item.get("status") or {}
        labels = {"namespace": item["metadata"]["namespace"], "name": item["metadata"]["name"], "title": spec.get("displayName") or item["metadata"]["name"]}
        text = spec.get("help", "")
        if spec.get("runbook"):
            text = (text + " Steps: " + RUNBOOK_URL + spec["runbook"]).strip()
        if status.get("expiresAt"):
            expires = parse_time(status["expiresAt"])
            add("credential_expires_timestamp_seconds", expires, **labels, help=text)
            add("credential_remind_timestamp_seconds", expires - duration(spec.get("remindBefore", "0s")), **labels, help=text)
        if spec.get("lifetime") or spec.get("expires"):
            add("credential_expiry_known", int(true(item, "ExpiryKnown")), **labels)
        if status.get("verified") in ("Passed", "Failed"):
            add("credential_verified", int(status["verified"] == "Passed"), **labels)
    for item in kube.list("volumebudgets"):
        spec, status = item["spec"], item.get("status") or {}
        labels = {"namespace": item["metadata"]["namespace"], "claim": spec["claimName"]}
        measured = true(item, "Measured")
        add("volume_measured", int(measured), **labels)
        used = quantity(status.get("used", ""))
        if used is not None and measured:
            add("volume_used_bytes", used, **labels, node=status.get("node", ""))
        add("volume_soft_limit_bytes", quantity(spec["softLimit"]), **labels)
        if spec.get("hardLimit"):
            add("volume_hard_limit_bytes", quantity(spec["hardLimit"]), **labels)
        add("volume_stopped", int(bool(status.get("stopped"))), **labels)
    for item in kube.list("vpnegresses"):
        status = item.get("status") or {}
        namespace = item["metadata"]["namespace"]
        add("vpn_egress_locked_down", int(true(item, "LockedDown")), namespace=namespace)
        add("vpn_egress_leak", int(status.get("result") == "Leak"), namespace=namespace)
        add("vpn_egress_answered_timestamp_seconds", parse_time(status.get("answeredAt") or item["metadata"]["creationTimestamp"]), namespace=namespace)
    for item in kube.list("homeservices"):
        for found in (item.get("status") or {}).get("conditions") or []:
            if found.get("reason") != "NotInstalled":
                add("home_service_created", int(found.get("status") == "True"), namespace=item["metadata"]["namespace"], name=item["metadata"]["name"], part=found["type"])
    for item in kube.list("maintenancewindows"):
        if (item.get("status") or {}).get("phase") == "Open":
            add("maintenance_window_open", 1, name=item["metadata"]["name"], machines=", ".join(item["spec"].get("machines") or []))
    return out


def cert_manager(kube):
    out = []
    for item in kube.list("certificates"):
        issuer = item["spec"].get("issuerRef", {})
        labels = {"name": item["metadata"]["name"], "namespace": item["metadata"]["namespace"], "issuer_name": issuer.get("name", ""),
                  "issuer_kind": issuer.get("kind", ""), "issuer_group": issuer.get("group", "")}
        status = item.get("status") or {}
        if status.get("notAfter"):
            out.append(("certmanager_certificate_expiration_timestamp_seconds", labels, parse_time(status["notAfter"])))
        ready = (condition(item, "Ready") or {}).get("status", "Unknown")
        for state in ("True", "False", "Unknown"):
            out.append(("certmanager_certificate_ready_status", dict(labels, condition=state), int(ready == state)))
    return out


def cadvisor(kube, node):
    """Rates for the counters, and values for the rest."""
    out = []
    for pod in kube.list("pods", where=lambda pod: pod["spec"].get("nodeName") == node and pod["status"].get("phase") == "Running"):
        meta = pod["metadata"]
        container = pod["spec"]["containers"][0]["name"]
        number = seed(meta["name"])
        labels = {"namespace": meta["namespace"], "pod": meta["name"], "container": container, "name": hashlib.md5(meta["name"].encode()).hexdigest(),
                  "image": pod["spec"]["containers"][0]["image"]}
        out.append(("container_cpu_usage_seconds_total", labels, ("rate", 0.004 + 0.05 * number)))
        out.append(("container_memory_working_set_bytes", labels, (30 + 260 * number) * 2 ** 20))
        network = {"namespace": meta["namespace"], "pod": meta["name"], "interface": "eth0", "name": hashlib.md5(meta["name"].encode()).hexdigest()}
        out.append(("container_network_transmit_bytes_total", network, ("rate", 400 + 9000 * number)))
        out.append(("container_network_receive_bytes_total", network, ("rate", 600 + 9000 * number)))
    return out


def running_on(world, workload):
    """{Pi: whether it answers} for the pods of this deployment or daemon set. One that crashes has an address,
    so Prometheus still tries, and gets no answer. One on a Pi without Kubernetes goes on answering."""
    namespace, name = workload
    pods = world.kube.list("pods", namespace, where=lambda pod: (pod["metadata"].get("labels") or {}).get("app.kubernetes.io/name") == name
                           and pod["status"].get("phase") == "Running")
    found = {}
    for pod in pods:
        node = pod["spec"].get("nodeName")
        runs = any("running" in (container.get("state") or {}) for container in pod["status"].get("containerStatuses") or [])
        found[node] = int(runs and world.machines[node].answers())
    return found


def sync(world, since=None):
    """Brings the derived series in line with the objects. Changes count from "since", or from now."""
    kube = world.kube
    since = time.time() if since is None else since
    with world.lock:
        first = not world.facts.get("derived_once")
        world.facts["derived_once"] = True
        for target in list(world.targets.values()):
            if target.workload:
                nodes = running_on(world, target.workload)
                if target.instance is None or target.instance not in NODES:
                    wanted = next(iter(nodes.values()), None)
                    target.node = next(iter(nodes), getattr(target, "node", None))
                else:
                    wanted = nodes.get(target.instance)
                    target.node = target.instance
                if target.reachable.last() != wanted:
                    target.reachable.set(wanted, since=float("-inf") if first else since)
            if not target.derived:
                continue
            rows = {"kube-state-metrics": lambda: kube_state_metrics(kube), "operator": lambda: operator(kube),
                    "cert-manager": lambda: cert_manager(kube), "cadvisor": lambda: cadvisor(kube, target.instance.split(":")[0])}[target.derived]()
            seen = set()
            for name, labels, value in rows:
                rate = isinstance(value, tuple)
                value = value[1] if rate else value
                series = (Counter if rate else Series)(name, labels, None)
                found = target.series.get(series.key)
                seen.add(series.key)
                if found is None:
                    series.changes = [(float("-inf"), value)] if first else [(float("-inf"), None), (since, value)]
                    target.series[series.key] = series
                elif found.pinned:
                    continue
                elif found.last() is None or (not rate and found.last() != value):
                    found.set(value, since=since)
            for key, series in target.series.items():
                if key not in seen and not series.pinned and series.last() is not None:
                    series.set(None, since=since)
