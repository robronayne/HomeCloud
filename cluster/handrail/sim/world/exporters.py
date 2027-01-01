"""What Prometheus scrapes, the list of what there is to scrape, and the past as a file."""
import json
import re
import time

from . import web

# How far back the past goes for a metric, in hours. The longest graph or rule that reads it decides
PAST = [
    (r"homecloud_(backup|restore_test)_.*|homecloud_patch_last_success_timestamp_seconds", 14 * 24),
    (r"certmanager_certificate_expiration_timestamp_seconds|homecloud_disk_damaged_files|homecloud_credential_.*_timestamp_seconds"
     r"|node_filesystem_(avail|size)_bytes|homecloud_volume_.*", 7 * 24),
    (r"homecloud_disk_write_test_seconds|homecloud_update_success", 3 * 24),
    (r"loki_distributor_bytes_received_total|falcosecurity_falco_rules_matches_total|argo_cronworkflow_failed", 26),
]
USUAL = 6


def escape(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def labels_text(labels):
    return "{" + ",".join(f'{key}="{escape(value)}"' for key, value in sorted(labels.items())) + "}" if labels else ""


def number(value):
    if value == int(value) and abs(value) < 1e15:
        return str(int(value))
    return repr(float(value))


def find(world, job, instance):
    """The target for a path. A deployment has one target, whatever Pi its pod is on."""
    return world.targets.get((job, instance)) or world.targets.get((job, None))


def allowed(world, target):
    """What the real exporter and the real scrape job let through, as in the chart."""
    patterns = []
    if target.derived == "kube-state-metrics":
        patterns.append(re.compile("|".join(world.settings.get("ksm_metrics") or [".*"])))
    keep = (world.settings.get("keep") or {}).get(target.job)
    if keep:
        patterns.append(re.compile(keep))
    return lambda name: all(pattern.fullmatch(name) for pattern in patterns)


def render(world, target, at=None):
    at = time.time() if at is None else at
    passes = allowed(world, target)
    names = {}
    for series in list(target.series.values()):
        if not passes(series.name):
            continue
        value = series.at(at)
        if value is not None:
            names.setdefault(series.name, []).append(f"{series.name}{labels_text(series.labels)} {number(value)}")
    lines = []
    for name in sorted(names):
        kind = "counter" if name.endswith("_total") else "gauge"
        lines.append(f"# TYPE {name} {kind}")
        lines += names[name]
    return "\n".join(lines) + "\n"


def app(world):
    def answer(request):
        parts = request.path.strip("/").split("/")
        if parts[0] != "metrics" or len(parts) != 3:
            return web.Response(404, "Not here")
        target = find(world, parts[1], parts[2])
        state = target.state(time.time()) if target else None
        if not state:
            return web.Response(503 if state == 0 else 404, "This target is down")
        if target.job == "handrail":
            if "handrail-metrics" in world.cut:
                return web.Response(503, "This target is down")
            try:
                return web.forward(request_for(request, "/metrics"), "handrail", 3000, timeout=8)
            except OSError:
                return web.Response(503, "Handrail does not answer")
        return web.Response(200, render(world, target), "text/plain; version=0.0.4")
    return answer


def request_for(request, path):
    request.target = path
    return request


def discover(world, job):
    """For http_sd_configs: the targets of a job that are there now."""
    found = []
    for (name, instance), target in world.targets.items():
        if name != job or target.reachable.at(time.time()) is None:
            continue
        instance = instance or getattr(target, "node", None) or "unknown"
        found.append({"targets": ["world:9100"], "labels": {"instance": instance, "__metrics_path__": f"/metrics/{job}/{instance}"}})
    return found


def scrape_config(world, chart, interval="5s"):
    """prometheus.yml, with the jobs, the filters and honor_labels of the chart. Only where to find each target differs."""
    config = chart["config"]
    jobs = []
    keep = {}
    for job in config["scrapeConfigs"]:
        name = job["jobName"]
        if name == "prometheus":
            entry = {"job_name": name, "static_configs": [{"targets": ["localhost:9090"]}]}
        else:
            entry = {"job_name": name, "http_sd_configs": [{"url": f"http://world:8900/sd/{name}", "refresh_interval": "5s"}]}
        if job.get("keepMetrics"):
            keep[name] = job["keepMetrics"]
        jobs.append((entry, job))
    for job in config["podScrapeConfigs"]:
        name = job["jobName"]
        entry = {"job_name": name, "http_sd_configs": [{"url": f"http://world:8900/sd/{name}", "refresh_interval": "5s"}]}
        if job.get("honorLabels"):
            entry["honor_labels"] = True
        if job.get("keepMetrics"):
            keep[name] = job["keepMetrics"]
        jobs.append((entry, job))
    for entry, job in jobs:
        if job.get("keepMetrics"):
            entry["metric_relabel_configs"] = [{"source_labels": ["__name__"], "regex": job["keepMetrics"], "action": "keep"}]
    world.settings["keep"] = keep
    world.settings["honor"] = {job["jobName"] for job in config["podScrapeConfigs"] if job.get("honorLabels")}
    world.settings["ksm_metrics"] = chart["kubeStateMetrics"]["metrics"]
    for target in world.targets.values():
        target.honor = target.job in world.settings["honor"]
    return {
        "global": {"scrape_interval": interval, "scrape_timeout": "4s", "evaluation_interval": interval},
        "rule_files": ["/shared/prometheus/alerts.yaml"],
        "alerting": {"alertmanagers": [{"static_configs": [{"targets": ["alertmanager:9093"]}]}]},
        "scrape_configs": [entry for entry, _ in jobs],
    }


def hours_of(series):
    if series.deep:
        return 14 * 24
    for pattern, hours in PAST:
        if re.fullmatch(pattern, series.name):
            return hours
    return USUAL


def moments(now, hours):
    """Every 30 seconds for the last hour, every 2 minutes for 6 hours, and every 4 minutes before that."""
    found = []
    at = now - hours * 3600
    while at < now - 6 * 3600:
        found.append(at)
        at += 240
    at = max(at, now - 6 * 3600)
    while at < now - 3600:
        found.append(at)
        at += 120
    at = max(at, now - 3600)
    while at <= now:
        found.append(at)
        at += 30
    return found


def history(world, now=None):
    """The past of every series, in the OpenMetrics text that promtool reads. Yields pieces of it."""
    now = float(int(time.time() if now is None else now))
    grids = {}
    for target in list(world.targets.values()):
        if target.job == "handrail":
            continue  # The real one, which was not there before
        instance = target.instance or getattr(target, "node", None) or "unknown"
        passes = allowed(world, target)
        base = {"job": target.job, "instance": instance}
        usual = grids.setdefault(USUAL, moments(now, USUAL))
        states = [target.state(at) for at in usual]
        lines = [f'up{labels_text(base)} {state} {int(at)}' for at, state in zip(usual, states) if state is not None]
        for series in list(target.series.values()):
            if not passes(series.name):
                continue
            hours = hours_of(series)
            grid = grids.setdefault(hours, moments(now, hours))
            labels = dict(series.labels)
            for key in ("job", "instance"):
                if key in labels and not target.honor:
                    labels["exported_" + key] = labels.pop(key)
            head = f"{series.name}{labels_text({**base, **labels} if not target.honor else {**base, **labels})} "
            for at in grid:
                if target.state(at) != 1:
                    continue
                value = series.at(at)
                if value is not None:
                    lines.append(f"{head}{number(value)} {int(at)}")
        if lines:
            yield "\n".join(lines) + "\n"
    yield "# EOF\n"


def control(world, request):
    """The parts of the control port that are about metrics. None for other paths."""
    if request.path.startswith("/sd/"):
        return web.as_json(discover(world, request.path.removeprefix("/sd/")))
    if request.path == "/history.openmetrics":
        send = request.stream(200, "application/openmetrics-text")
        for piece in history(world):
            send(piece)
        return web.STREAMED
    if request.path == "/series":
        names = {}
        for target in world.targets.values():
            passes = allowed(world, target)
            for series in target.series.values():
                if passes(series.name) and series.last() is not None:
                    names.setdefault(series.name, set()).add(target.job)
        return web.Response(200, json.dumps({name: sorted(jobs) for name, jobs in sorted(names.items())}), "application/json")
    return None
