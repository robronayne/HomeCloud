"""Starts the simulator: builds the healthy HomeCloud, breaks what the scenario says, and serves all of it."""
import json
import os
import pathlib
import threading
import time
import traceback

import yaml

from . import baseline, derived, exporters, faults, net, setup, web
from .controller import Controller
from .kube import Kube
from .logs import Logs
from .machines import Commands
from .model import World

SCENARIO = pathlib.Path(os.environ.get("SIM_SCENARIO", "/scenario/scenario.yaml"))
# Where a name that is asked through the VPN proxy really leads. Nothing else can be reached through it
PROXIED = {"api.github.com": ("127.0.0.1", 443), "api.tailscale.com": ("127.0.0.1", 443)}


def load_scenario(world):
    if not SCENARIO.exists():
        world.facts["scenario"] = {"alert": None, "variant": None, "variants": {}}
        return {}
    scenario = yaml.safe_load(SCENARIO.read_text()) or {}
    variants = scenario.get("variants") or {}
    wanted = os.environ.get("SIM_VARIANT") or "default"
    name = next(iter(variants), None) if wanted == "default" else wanted
    if name is not None and name not in variants:
        raise SystemExit(f"{SCENARIO} has no variant {name}. It has: {', '.join(variants)}")
    world.facts["scenario"] = {"alert": scenario.get("alert"), "family": scenario.get("family"), "variant": name, "variants": variants,
                               "about": scenario.get("about"), "title": scenario.get("title")}
    return variants.get(name) or {}


def control(world, state):
    def answer(request):
        path = request.path
        if path == "/healthz":
            return web.Response(200 if state.get("ready") else 503, "ok" if state.get("ready") else "starting")
        found = exporters.control(world, request)
        if found is not None:
            return found
        parts = path.strip("/").split("/")
        if parts[0] == "machine" and len(parts) == 3:
            if parts[2] == "state":
                machine = world.machines.get(parts[1])
                if machine:
                    machine.holds(request.query)
                return web.Response(200, "on" if machine and machine.answers() and not machine.facts.get("no_ssh") else "off")
            if parts[2] == "run" and request.method == "POST":
                argv = [part.decode(errors="replace") for part in request.body.split(b"\0") if part]
                code, output = world.commands.run(parts[1], argv)
                return web.Response(200, f"{code}\n{output}")
        if path == "/journal":
            since = float(request.query.get("since") or 0)
            with world.lock:
                return web.as_json([event for event in world.journal if event["at"] > since])
        if path == "/taps":
            since = float(request.query.get("since") or 0)
            with world.lock:
                return web.as_json([entry for tap in state["taps"] for entry in tap.asked if entry["at"] > since])
        if path == "/scenario":
            return web.as_json(dict(world.facts["scenario"], started=world.started, loki=world.logs.reachable,
                                    machines={name: machine.answers() for name, machine in world.machines.items()},
                                    rules=world.settings.get("rules"), log_rules=world.settings.get("log_rules")))
        if path == "/fault" and request.method == "POST":
            try:
                with world.lock:
                    for entry in request.json().get("faults") or []:
                        faults.apply(world, entry)
                    world.facts.pop("dirty", None)
                return web.as_json({"done": True})
            except Exception as error:  # noqa: BLE001
                traceback.print_exc()
                return web.as_json({"error": repr(error)}, 400)
        if path == "/vault":
            # Which items were written, and never what was written
            return web.as_json({item: {"at": entry["at"], "length": len(entry["password"]), "username": entry.get("username")}
                                for item, entry in (world.facts.get("vault") or {}).items()})
        if path == "/vault/holds" and request.method == "POST":
            # Lets the verifier ask whether a value arrived, without the simulator telling it
            body = request.json()
            entry = (world.facts.get("vault") or {}).get(body.get("item")) or {}
            return web.as_json({"same": entry.get("password") == body.get("password")})
        if path == "/":
            scenario = world.facts["scenario"]
            lines = [f"Handrail simulation: {scenario.get('alert') or 'no scenario'} / {scenario.get('variant')}", "",
                     "/journal   what happened", "/taps      what Handrail asked Prometheus, Loki and Alertmanager", "/scenario  what is expected",
                     "/series    every metric the simulated exporters serve", "", "Machines:"]
            lines += [f"  {name}: {'on' if machine.answers() else 'OFF'}" for name, machine in world.machines.items()]
            return web.Response(200, "\n".join(lines) + "\n")
        return web.Response(404, "Not here")
    return answer


def main():
    world = World()
    world.kube = Kube(world)
    world.logs = Logs(world)
    world.settings.update(tailscale_id=os.environ.get("TAILSCALE_CLIENT_ID", ""), tailscale_secret=os.environ.get("TAILSCALE_CLIENT_SECRET", ""),
                          webhook_token=os.environ.get("HANDRAIL_WEBHOOK_TOKEN", ""))
    baseline.build(world)
    tls = setup.everything(world)
    world.controller = Controller(world)
    world.commands = Commands(world)
    derived.sync(world)
    variant = load_scenario(world)
    faults.past_logs(world)
    faults.wire(world)
    for entry in variant.get("faults") or []:
        faults.apply(world, entry)
    world.facts.pop("dirty", None)
    derived.sync(world)

    state = {"ready": False}
    taps = [net.Tap(world, "prometheus", "prometheus", 9090), net.Tap(world, "loki", "loki", 3100, optional=True),
            net.Tap(world, "alertmanager", "alertmanager", 9093)]
    state["taps"] = taps
    web.serve(8900, control(world, state), "control")
    web.serve(9100, exporters.app(world), "exporters")
    web.serve(9090, taps[0].app, "prometheus tap")
    web.serve(3100, taps[1].app, "loki tap")
    web.serve(9093, taps[2].app, "alertmanager tap")
    web.serve(80, net.webhook(world), "handrail service")
    web.serve(8080, net.ntfy(world), "ntfy")
    web.serve(9095, net.heartbeat(world), "heartbeat")
    web.serve(443, net.outside(world), "kubernetes and the internet", tls=tls)
    web.serve(8088, net.vault_writer(world), "vault writer", tls=tls)
    web.serve(8443, net.edge(world), "edge", tls=tls)
    web.serve(8888, lambda request: web.Response(405, "Only CONNECT"), "vpn proxy",
              connect=lambda host, port: PROXIED.get(host) if "proxy" not in world.cut and port == 443 else None)
    world.relays = {"database": web.Relay(5432, "database", 5432, "database"), "vm": web.Relay(2222, "machine-vm", 2222, "vm ssh")}
    state["ready"] = True
    setup.ready()
    scenario = world.facts["scenario"]
    print(f"The simulator is ready: {scenario.get('alert') or 'no scenario'} / {scenario.get('variant')}", flush=True)

    def loop():
        while True:
            try:
                world.tick()
                world.controller.tick()
                world.relays["database"].set_cut("database" in world.cut or not world.machines["postgres"].answers())
                world.relays["vm"].set_cut(not world.machines["vm"].answers())
                world.logs.flush()
            except Exception:  # noqa: BLE001
                traceback.print_exc()
            time.sleep(0.5)
    threading.Thread(target=loop, name="loop", daemon=True).start()
    threading.Event().wait()


if __name__ == "__main__":
    main()
