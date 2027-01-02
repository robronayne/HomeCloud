"""What reacts in a real cluster when an object changes, in a few lines each.

A restarted deployment gets a new pod that is ready a few seconds later. An ExternalSecret that is asked to
sync gets a new refreshTime. A VpnEgress whose test was cleared is tested again. A Workflow runs through
its steps. A Pi whose kubelet stops is not ready. Scenarios decide what does not recover, in "broken".
"""
import time
import uuid

from . import derived
from .baseline import NODES, pod_status, short
from .kube import condition, parse_time, set_condition, stamp

DAY = 86400


class Controller:
    def __init__(self, world):
        self.world = world
        self.kube = world.kube
        # What does not come back by itself: ("deployment", namespace, name) and the like, with why.
        # "heals" names what repairs it: "restart", "sync", "deploy", or None for nothing from here
        self.broken = {}
        # Namespaces whose pods get around the VPN, with what ends that
        self.leaking = {}
        self.ready = {}
        self.kube.after.append(self.react)
        world.on(self.heard)

    # ---- helpers ----
    def later(self, seconds, action, label=""):
        self.world.later(seconds, action, label)

    def dirty(self):
        self.world.facts["dirty"] = True

    def pods_of(self, namespace, name):
        return self.kube.list("pods", namespace, where=lambda pod: (pod["metadata"].get("labels") or {}).get("app.kubernetes.io/name") == name)

    def node_ready(self, name):
        node = self.kube.get("nodes", name)
        return bool(node) and (condition(node, "Ready") or {}).get("status") == "True"

    def place(self, before=None):
        """A Pi that can take a new pod: where it was, or else a worker that works."""
        fine = [name for name in NODES if self.node_ready(name) and not (self.kube.get("nodes", name).get("spec") or {}).get("unschedulable")]
        if before in fine:
            return before
        workers = [name for name in fine if name != "master"]
        return (workers or fine or [before or "worker1"])[0]

    # ---- reactions ----
    def heard(self, event):
        """What the operator learns by itself. The date of the VM's key is in Vaultwarden, and not in a secret of the cluster."""
        if event["kind"] == "vault_write" and event["item"] == "protonvpn-wireguard-vm":
            self.later(4.0, lambda: self.credential_changed("vpn", "protonvpn-vm", event["item"]), "the new date of the VM's key")

    def react(self, verb, plural, old, new, by):
        self.dirty()
        item = new or old
        namespace, name = item["metadata"].get("namespace", ""), item["metadata"]["name"]
        if plural == "deployments" and verb == "MODIFIED":
            before, now = old["spec"], new["spec"]
            restarted = before["template"] != now["template"]
            if restarted or before.get("replicas") != now.get("replicas"):
                self.world.emit("deployment_changed", namespace=namespace, name=name, restarted=restarted, replicas=now.get("replicas"), by=by)
                self.later(1.0, lambda: self.roll(namespace, name, restarted), f"roll {namespace}/{name}")
        elif plural == "externalsecrets" and verb == "MODIFIED":
            if annotation(old, "force-sync") != annotation(new, "force-sync"):
                self.later(2.0, lambda: self.sync_secret(namespace, name), f"sync {namespace}/{name}")
        elif plural == "gitrepositories" and verb == "MODIFIED":
            asked = annotation(new, "reconcile.fluxcd.io/requestedAt")
            if asked and asked != annotation(old, "reconcile.fluxcd.io/requestedAt"):
                self.later(2.0, lambda: self.reconcile(namespace, name, asked), "flux reconcile")
        elif plural == "vpnegresses" and verb == "MODIFIED":
            if (old.get("status") or {}).get("testedAt") and not (new.get("status") or {}).get("testedAt"):
                self.later(6.0, lambda: self.test_lockdown(namespace), f"test the lockdown of {namespace}")
        elif plural == "jobs" and verb == "ADDED" and by != "sim":
            self.start_job(namespace, name)
        elif plural == "workflows" and verb == "ADDED" and by != "sim":
            self.start_workflow(namespace, name)
        elif plural == "maintenancewindows" and verb == "ADDED":
            self.later(0.5, lambda: self.kube.change("maintenancewindows", name, None, lambda window: window.setdefault("status", {}).update(
                phase="Open", opensAt=stamp(), endsAt=stamp(time.time() + derived.duration(window["spec"].get("duration", "1h"))))), "open the window")

    def roll(self, namespace, name, restarted):
        deployment = self.kube.get("deployments", name, namespace)
        if not deployment:
            return
        wanted = deployment["spec"].get("replicas", 1)
        pods = self.pods_of(namespace, name)
        generation = deployment["metadata"]["generation"]
        if wanted == 0:
            for pod in pods:
                self.kube.delete("pods", pod["metadata"]["name"], namespace)
            self.set_status(namespace, name, generation, 0, 0)
            self.world.emit("deployment_stopped", namespace=namespace, name=name)
            return
        if pods and not restarted:
            return
        before = pods[0]["spec"].get("nodeName") if pods else self.world.facts.get(("node_of", namespace, name))
        for pod in pods:
            self.kube.delete("pods", pod["metadata"]["name"], namespace)
        node = self.place(before)
        self.world.facts[("node_of", namespace, name)] = node
        hash_now = uuid.uuid4().hex[:9]
        labels = {"app.kubernetes.io/name": name, "pod-template-hash": hash_now}
        pod_name = f"{name}-{hash_now}-{uuid.uuid4().hex[:5]}"
        self.kube.put("pods", {
            "metadata": {"namespace": namespace, "name": pod_name, "labels": labels,
                         "ownerReferences": [{"apiVersion": "apps/v1", "kind": "ReplicaSet", "name": f"{name}-{hash_now}", "uid": short(name, 12), "controller": True}]},
            "spec": {"nodeName": node, "containers": deployment["spec"]["template"]["spec"]["containers"]},
            "status": dict(pod_status(node, name, time.time(), False, waiting="ContainerCreating", phase="Pending"), containerStatuses=[
                {"name": name, "ready": False, "started": False, "restartCount": 0, "image": "", "imageID": "", "state": {"waiting": {"reason": "ContainerCreating"}}, "lastState": {}}])})
        self.set_status(namespace, name, generation, 1, 0)
        takes = self.world.facts.get("rollout_seconds", 4)
        self.later(takes, lambda: self.started(namespace, name, pod_name, restarted), f"start {namespace}/{name}")

    def started(self, namespace, name, pod_name, restarted):
        pod = self.kube.get("pods", pod_name, namespace)
        deployment = self.kube.get("deployments", name, namespace)
        if not pod or not deployment:
            return
        trouble = self.broken.get(("deployment", namespace, name))
        if trouble and trouble.get("heals") == "restart" and restarted:
            self.broken.pop(("deployment", namespace, name))
            self.world.emit("healed", what=f"deployment {namespace}/{name}", by="restart")
            trouble = None
        node = pod["spec"]["nodeName"]
        if trouble:
            pod["status"] = pod_status(node, name, time.time(), False, restarts=3, waiting=trouble.get("reason", "CrashLoopBackOff"))
        else:
            pod["status"] = pod_status(node, name, time.time(), True)
        self.kube.put("pods", pod)
        self.set_status(namespace, name, deployment["metadata"]["generation"], 1, 0 if trouble else 1)
        self.world.emit("deployment_started", namespace=namespace, name=name, works=not trouble)

    def set_status(self, namespace, name, generation, replicas, available, since=None):
        def work(deployment):
            status = deployment.setdefault("status", {})
            status.update(observedGeneration=generation, replicas=replicas, updatedReplicas=replicas, readyReplicas=available, availableReplicas=available)
            status.pop("unavailableReplicas", None)
            if replicas > available:
                status["unavailableReplicas"] = replicas - available
            fine = available >= replicas
            set_condition(deployment, "Available", "True" if fine else "False", "MinimumReplicasAvailable" if fine else "MinimumReplicasUnavailable",
                          "Deployment has minimum availability." if fine else "Deployment does not have minimum availability.", at=since)
        self.kube.change("deployments", name, namespace, work)

    def break_deployment(self, namespace, name, reason="CrashLoopBackOff", heals="restart", since=None):
        """Its pod does not start any more."""
        self.broken[("deployment", namespace, name)] = {"reason": reason, "heals": heals}
        at = time.time() if since is None else since
        for pod in self.pods_of(namespace, name):
            pod["status"] = pod_status(pod["spec"]["nodeName"], name, at, False, restarts=14, waiting=reason)
            self.kube.put("pods", pod)
        deployment = self.kube.get("deployments", name, namespace)
        self.set_status(namespace, name, deployment["metadata"]["generation"], deployment["spec"].get("replicas", 1), 0, since=at)

    def sync_secret(self, namespace, name):
        trouble = self.broken.get(("secret", namespace, name))
        if trouble and trouble.get("heals") == "sync":
            self.broken.pop(("secret", namespace, name))
            trouble = None

        def work(secret):
            if trouble:
                set_condition(secret, "Ready", "False", "SecretSyncedError", trouble.get("reason", "could not get secret data from provider"))
            else:
                secret["status"]["refreshTime"] = stamp()
                secret["status"]["syncedResourceVersion"] = "1-" + uuid.uuid4().hex[:8]
                set_condition(secret, "Ready", "True", "SecretSynced", "secret synced")
        self.kube.change("externalsecrets", name, namespace, work)
        if not trouble:
            self.world.emit("secret_synced", namespace=namespace, name=name)
            self.credential_changed(namespace, name)

    def credential_changed(self, namespace, name, item=None):
        """The operator sees that the secret has a new value, and checks that it works."""
        items = self.world.settings.get("handrail", {}).get("keys", {}).get("items", {})
        item = item or next((key for key, entry in items.items() if f"{namespace}/{name}" in (entry.get("secrets") or [])), None)
        written = (self.world.facts.get("vault") or {}).get(item)
        credential = self.kube.get("expiringcredentials", name, namespace)
        if not credential or not written or written.get("seen"):
            return
        written["seen"] = True
        rejected = self.broken.get(("credential", namespace, name))

        def work(found):
            status = found.setdefault("status", {})
            status["changedAt"] = stamp()
            status["expiresAt"] = stamp(time.time() + derived.duration(found["spec"].get("lifetime", "365d")))
            set_condition(found, "ExpiryKnown", "True", "Known", "Expires on " + status["expiresAt"][:10])
            if found["spec"].get("verify"):
                status.pop("verified", None)
                status.pop("verifiedAt", None)
        self.kube.change("expiringcredentials", name, namespace, work)
        if credential["spec"].get("verify"):
            deployment = credential["spec"]["verify"].get("deployment")
            self.kube.change("deployments", deployment, namespace, lambda found: found["spec"]["template"]["metadata"].setdefault("annotations", {}).update(
                {"homecloud.internal/secret-changed": stamp()}))

            def verify():
                def result(found):
                    found["status"].update(verified="Failed" if rejected else "Passed", verifiedAt=stamp())
                self.kube.change("expiringcredentials", name, namespace, result)
                self.world.emit("credential_verified", namespace=namespace, name=name, passed=not rejected)
            self.later(8.0, verify, f"verify {namespace}/{name}")

    def reconcile(self, namespace, name, asked):
        trouble = self.broken.get(("flux", "source"))

        def work(repository):
            repository["status"]["lastHandledReconcileAt"] = asked
            if trouble:
                set_condition(repository, "Ready", "False", "GitOperationFailed", trouble.get("reason", "failed to checkout and determine revision"))
            else:
                revision = (repository["status"].get("artifact") or {}).get("revision", "main@sha1:unknown")
                set_condition(repository, "Ready", "True", "Succeeded", f"stored artifact for revision '{revision}'")
        self.kube.change("gitrepositories", name, namespace, work)
        self.world.emit("flux_reconciled", works=not trouble)
        if trouble:
            return
        # What only waited for another try comes back with it
        for key in [key for key, entry in self.broken.items() if entry.get("heals") == "deploy"]:
            entry = self.broken.pop(key)
            self.later(3.0, entry["repair"], f"repair {key}")
            self.world.emit("healed", what=" ".join(key), by="deploy")

    def test_lockdown(self, namespace):
        leak = self.leaking.get(namespace)
        locked = lambda egress: (condition(egress, "LockedDown") or {}).get("status") == "True"  # noqa: E731
        proves = self.world.facts.get("vpn_works", True)

        def work(egress):
            status = egress.setdefault("status", {})
            status["testedAt"] = stamp()
            status["run"] = status.get("run", 0) + 1
            if not proves:
                status.update(result="Inconclusive", leaks=0, tested="6 pods tried, but the VPN gave no answer either")
                set_condition(egress, "Tested", "False", "Inconclusive", "The internet or the VPN is down, so the test proves nothing")
                return
            status["answeredAt"] = status["testedAt"]
            if leak or not locked(egress):
                status.update(result="Leak", leaks=(leak or {}).get("pods", 6), tested="6 pods tried")
                set_condition(egress, "Tested", "False", "Leak", "Test pods reached the internet with the address of your home connection")
            else:
                status.update(result="Safe", leaks=0, tested="6 pods tried, none got out")
                set_condition(egress, "Tested", "True", "Safe", "No test pod reached the internet without the VPN")
        self.kube.change("vpnegresses", "vpn", namespace, work)
        after = self.kube.get("vpnegresses", "vpn", namespace)
        self.world.emit("lockdown_tested", namespace=namespace, result=after["status"].get("result"))
        if self.world.logs:
            self.world.logs.write({"service": "vpn-test", "namespace": namespace, "node": "worker2"},
                                  f"{after['status'].get('result')}: {after['status'].get('tested')}")

    def start_job(self, namespace, name):
        trouble = self.broken.get(("job", namespace))
        self.kube.change("jobs", name, namespace, lambda job: job.setdefault("status", {}).update(startTime=stamp(), active=1))
        says = (trouble or {}).get("says") or ["Dumping the database of Vaultwarden", "upload: vaultwarden.tar.zst.age to s3://garage/vaultwarden-backups/",
                                                "upload: vaultwarden.tar.zst.age to s3://homecloud-vault-us-west-1/", "The backup worked"]
        if self.world.logs:
            for index, line in enumerate(says):
                self.later(1 + index, lambda line=line: self.world.logs.write({"namespace": namespace, "service": "vaultwarden-backup", "node": "worker1"}, line), "job log")

        def done():
            def work(job):
                status = job.setdefault("status", {})
                status.pop("active", None)
                if trouble:
                    status["failed"] = 1
                    set_condition(job, "Failed", "True", "BackoffLimitExceeded", "Job has reached the specified backoff limit")
                else:
                    status.update(succeeded=1, completionTime=stamp())
                    set_condition(job, "Complete", "True", "CompletionsReached", "Reached expected number of succeeded pods")
            self.kube.change("jobs", name, namespace, work)
            if not trouble:
                # Kubernetes counts a job made from a CronJob by hand as one of its own
                self.kube.change("cronjobs", "vaultwarden-backup", namespace, lambda cron: cron["status"].update(lastSuccessfulTime=stamp()))
            self.world.emit("job_done", namespace=namespace, name=name, worked=not trouble)
        self.later(self.world.facts.get("job_seconds", 6), done, f"job {name}")

    def start_workflow(self, namespace, name):
        steps = self.world.facts["patching_steps"]
        trouble = self.broken.get(("patching",))
        self.kube.change("workflows", name, namespace, lambda flow: flow.update(status={"phase": "Running", "startedAt": stamp(), "progress": f"0/{len(steps)}", "nodes": {}}))
        self.world.emit("patching_started", name=name)

        def step(index):
            flow = self.kube.get("workflows", name, namespace)
            if not flow:
                return
            nodes = flow["status"]["nodes"]
            if index > 0:
                nodes[f"{name}-{index - 1}"].update(phase="Succeeded", finishedAt=stamp())
                if steps[index - 1] in self.world.machines:
                    self.patched(steps[index - 1])
            fails = trouble and trouble.get("at") == (steps[index] if index < len(steps) else None)
            if index == len(steps):
                flow["status"].update(phase="Succeeded", finishedAt=stamp(), progress=f"{len(steps)}/{len(steps)}")
            else:
                nodes[f"{name}-{index}"] = {"id": f"{name}-{index}", "displayName": steps[index], "type": "Pod", "templateName": "machine",
                                            "phase": "Failed" if fails else "Running", "startedAt": stamp()}
                flow["status"]["progress"] = f"{index}/{len(steps)}"
                if fails:
                    nodes[f"{name}-{index}"]["finishedAt"] = stamp()
                    nodes[f"{name}-{index}"]["message"] = trouble.get("reason", "It failed")
                    flow["status"].update(phase="Failed", finishedAt=stamp(), message=trouble.get("reason", "It failed"))
            self.kube.put("workflows", flow)
            if self.world.logs and index < len(steps):
                self.world.logs.write({"service": "patching", "namespace": "argo", "node": "worker2"},
                                      (trouble.get("says") if fails else None) or f"{steps[index]}: {'checking' if steps[index] in ('check', 'verify') else 'patching'}")
            if index < len(steps) and not fails:
                self.later(self.world.facts.get("patching_step_seconds", 3), lambda: step(index + 1), f"patching step {index + 1}")
            else:
                self.world.emit("patching_ended", name=name, phase=flow["status"]["phase"])
        self.later(1.0, lambda: step(0), "patching step 0")

    def patched(self, machine):
        now = time.time()
        target = self.world.node(machine)
        target.one("homecloud_patch_success").set(1)
        target.one("homecloud_patch_last_success_timestamp_seconds").set(now)
        if machine in NODES:
            self.kube.change("nodes", machine, None, lambda node: node.get("spec", {}).pop("unschedulable", None))

    # ---- what follows the machines ----
    def kubelet_works(self, name):
        machine = self.world.machines[name]
        service = "k3s.service" if machine.role == "master" else "k3s-agent.service"
        if not machine.answers() or machine.unit(service).active != "active":
            return False
        return machine.role != "master" or machine.facts.get("ssd") == "mounted"

    def follow_machines(self):
        """A Pi whose kubelet does not report is not ready a moment later, and its pods with it."""
        now = time.time()
        master = self.world.machines["master"]
        api = master.answers() and master.unit("k3s.service").active == "active" and master.facts.get("ssd") == "mounted"
        if "kubernetes" not in self.world.cut and self.kube.down == api:
            self.kube.down = not api
            self.world.emit("kubernetes_api", works=api)
        if self.kube.down:
            # Nobody is there to mark a Pi as not ready, and what the exporters last saw stays
            return
        for name in NODES:
            works = self.kubelet_works(name)
            seen = self.ready.setdefault(name, {"works": True, "since": now, "told": True})
            if works != seen["works"]:
                seen.update(works=works, since=now)
            if seen["told"] != works and now - seen["since"] >= self.world.facts.get("node_grace_seconds", 3):
                seen["told"] = works
                self.set_node(name, works)

    def set_node(self, name, works, since=None):
        def work(node):
            if works:
                set_condition(node, "Ready", "True", "KubeletReady", "kubelet is posting ready status", at=since)
            else:
                set_condition(node, "Ready", "Unknown", "NodeStatusUnknown", "Kubelet stopped posting node status.", at=since)
        self.kube.change("nodes", name, None, work)
        self.ready[name] = {"works": works, "since": since or time.time(), "told": works}
        for pod in self.kube.list("pods", where=lambda pod: pod["spec"].get("nodeName") == name and pod["status"].get("phase") == "Running"):
            container = pod["spec"]["containers"][0]["name"]
            namespace = pod["metadata"]["namespace"]
            owner = (pod["metadata"].get("labels") or {}).get("app.kubernetes.io/name")
            if works and self.broken.get(("deployment", namespace, owner)):
                continue
            started = parse_time(pod["status"].get("startTime")) or time.time()
            pod["status"] = pod_status(name, container, started, works, restarts=pod["status"]["containerStatuses"][0].get("restartCount", 0))
            self.kube.put("pods", pod)
        self.recount(since)
        self.world.emit("node_ready", node=name, ready=works)

    def recount(self, since=None):
        """Brings what deployments and daemon sets say about themselves in line with their pods."""
        ready = lambda pod: (condition(pod, "Ready") or {}).get("status") == "True"  # noqa: E731
        for deployment in self.kube.list("deployments"):
            namespace, name = deployment["metadata"]["namespace"], deployment["metadata"]["name"]
            pods = self.pods_of(namespace, name)
            self.set_status(namespace, name, deployment["metadata"]["generation"], len(pods), sum(1 for pod in pods if ready(pod)), since=since)
        for daemonset in self.kube.list("daemonsets"):
            namespace, name = daemonset["metadata"]["namespace"], daemonset["metadata"]["name"]
            count = sum(1 for pod in self.pods_of(namespace, name) if ready(pod))
            self.kube.change("daemonsets", name, namespace, lambda found: found["status"].update(numberReady=count, numberAvailable=count))

    def tick(self):
        self.follow_machines()
        with self.world.lock:
            if self.world.facts.pop("dirty", False):
                derived.sync(self.world)


def annotation(item, name):
    return ((item.get("metadata") or {}).get("annotations") or {}).get(name)
