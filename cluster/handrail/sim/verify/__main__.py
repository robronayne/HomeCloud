"""Walks through one alert as a person would, and compares what happens with what the scenario expects.

Runs in the world container: python -m verify. The steps are those of "What a Verification Checks" in ../README.md.
"""
import json
import os
import pathlib
import re
import sys
import time
import urllib.parse
import urllib.request

import pg8000.native

from . import page

WORDS = {"by", "on", "or", "and", "unless", "without", "group_left", "bool"}
# Only what failed
BRIEF = os.environ.get("SIM_BRIEF") == "1"
SECRETS = pathlib.Path("/tmp/secrets.json")


def ask(url, body=None):
    request = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=15) as answer:
            return json.loads(answer.read())
    except urllib.error.HTTPError as error:
        return json.loads(error.read() or b"{}")


def world(path, body=None):
    return ask("http://127.0.0.1:8900" + path, body)


def rows(sql, **values):
    connection = pg8000.native.Connection("postgres", host="database", password=os.environ["SIM_DB_PASSWORD"], database="handrail")
    try:
        return connection.run(sql, **values)
    finally:
        connection.close()


def matches(wanted, found):
    """/pattern/ is searched for, and everything else has to be the same."""
    if isinstance(wanted, str) and len(wanted) > 1 and wanted.startswith("/") and wanted.endswith("/"):
        return re.search(wanted[1:-1], str(found), re.S) is not None
    if isinstance(wanted, bool) or wanted is None:
        return wanted == found
    return str(wanted) == str(found)


def wait(seconds, look, every=1.5):
    end = time.time() + seconds
    while True:
        found = look()
        if found or time.time() > end:
            return found
        time.sleep(every)


class Verification:
    def __init__(self):
        self.scenario = world("/scenario")
        self.variant = self.scenario["variants"][self.scenario["variant"]] or {}
        self.expect = self.variant.get("expect") or {}
        self.lines = []
        self.browser = page.Browser()
        self.fingerprint = None
        self.started = time.time()

    def say(self, step, what, works, wanted=None, found=None):
        state = "skipped" if works is None else "passed" if works else "FAILED"
        self.lines.append({"step": step, "what": what, "state": state, "expected": wanted, "found": found})
        text = f"  {state:7} {step}: {what}"
        if works is False:
            text += f"\n            expected {wanted!r}\n            found    {str(found)[:900]!r}"
        if works is False or not BRIEF:
            print(text, flush=True)
        return bool(works)

    def alerts(self):
        return ask("http://alertmanager:9093/api/v2/alerts")

    # ---- 1 ----
    def alert(self):
        labels = {"alertname": self.scenario["alert"], **(self.expect.get("labels") or {})}

        def look():
            return next((alert for alert in self.alerts() if all(matches(value, alert["labels"].get(key)) for key, value in labels.items())), None)
        found = wait(100, look)
        if not self.say("alert", f"{labels['alertname']} fires after {time.time() - self.started:.0f} s", bool(found), labels, [alert["labels"] for alert in self.alerts()]):
            return False
        self.found = found
        self.fingerprint = found["fingerprint"]
        others = sorted({alert["labels"]["alertname"] for alert in self.alerts()} - {self.scenario["alert"], "Watchdog"})
        allowed = self.variant.get("also") or []
        surplus = [name for name in others if name not in allowed]
        self.say("alert", "no alert that the scenario does not name", not surplus, allowed, surplus)
        return True

    # ---- 2 ----
    def inbox(self):
        self.say("inbox", "sign in over HTTPS", self.browser.sign_in(os.environ["SIM_PASSWORD"]), True, False)
        status, front = self.browser.get("/")
        entry = front.first("a", "incident", href=f"/alerts/{self.fingerprint}")
        self.say("inbox", "the incident is in the list", entry is not None, self.fingerprint, front.text()[:400])
        if entry:
            title = (self.scenario.get("title") or self.found["annotations"].get("title") or "").format_map(self.found["labels"])
            title = title[:1].upper() + title[1:]
            self.say("inbox", "its title says what is wrong, and where", title in entry.text(), title, entry.text())
            wanted = self.expect.get("priority") or self.found["labels"]["priority"]
            self.say("inbox", f"its priority is {wanted}", entry.first("mark").text() == wanted, wanted, entry.first("mark").text())
        self.say("inbox", "Watchdog is on no page", "Watchdog" not in front.text(), "no Watchdog", front.text()[:200])
        if "database" in (self.variant.get("without") or []):
            return self.say("inbox", "PostgreSQL has it, through the webhook", None)
        kept = wait(20, lambda: rows("SELECT name FROM handrail.alerts WHERE fingerprint = :print", print=self.fingerprint))
        self.say("inbox", "PostgreSQL has it, through the webhook", bool(kept), "a row", kept)

    # ---- 3 ----
    def read(self):
        status, found = self.browser.get(f"/alerts/{self.fingerprint}")
        return dict(page.incident(found), status=status, text=found.text())

    def differences(self, found):
        """What does not match yet: [(what, expected, found)]."""
        wrong = []
        for key, wanted in (self.expect.get("checks") or {}).items():
            check = found["checks"].get(key)
            state, pattern = (wanted, None) if isinstance(wanted, str) else (wanted.get("state"), wanted.get("says"))
            if not check or (state and check["state"] != state):
                wrong.append((f"check {key}", state, check or "it is not there"))
            elif pattern and not matches(pattern, check["text"] + "\n" + check["lines"]):
                wrong.append((f"check {key} says", pattern, check["text"] + " " + check["lines"]))
        if "likely" in self.expect and found["likely"] != self.expect["likely"]:
            wrong.append(("the check to look at first", self.expect["likely"], found["likely"]))
        if "finding" in self.expect and not matches(self.expect["finding"], found["finding"]):
            wrong.append(("the finding", self.expect["finding"], found["finding"]))
        if "guide" in self.expect and not matches(self.expect["guide"], found["guide"]):
            wrong.append(("the link to the steps by hand", self.expect["guide"], found["guide"]))
        for node in self.expect.get("map") or []:
            # The page writes each word with a capital letter
            if not any(all(matches(str(value).lower(), vertex[key].lower()) for key, value in node.items()) for vertex in found["map"]):
                wrong.append((f"the map has {node.get('name')}", node, found["map"]))
        return wrong

    def diagnosis(self):
        complete = wait(60, lambda: (lambda found: found["checks"] and all(check["state"] != "loading" for check in found["checks"].values()) and found)(self.read()))
        if not self.say("diagnosis", "every check has answered", bool(complete), "no check that is loading", None if complete else self.read()["checks"]):
            return self.read()
        # An answer is good for up to a minute, so what the scenario started just now may take that long to be seen
        settled = wait(40, lambda: (lambda found: None if self.differences(found) else found)(self.read()), every=3) or self.read()
        wrong = self.differences(settled)
        for what, wanted, found in wrong:
            self.say("diagnosis", what, False, wanted, found)
        names = [*(self.expect.get("checks") or {})]
        self.say("diagnosis", f"{len(names)} checks, the finding and the map are as expected", not wrong, "no differences", f"{len(wrong)} differences")
        broken = {key: check["text"] for key, check in settled["checks"].items() if "The diagnostic check failed" in check["text"]}
        self.say("diagnosis", "no check fails by itself", not broken, {}, broken)
        silent = sorted(key for key, check in settled["checks"].items() if check["state"] == "unknown" and key not in (self.expect.get("checks") or {}) and key not in (self.expect.get("silent") or []))
        self.say("diagnosis", "no check is left without an answer", not silent, self.expect.get("silent") or [], {key: settled["checks"][key]["text"] for key in silent})
        return settled

    # ---- 4 ----
    def metrics(self):
        asked = [entry for entry in world("/taps") if entry.get("query") and entry["agent"].startswith("handrail")]
        refused = [(entry["query"], entry.get("error")) for entry in asked if entry["status"] >= 400]
        self.say("metrics", f"all {len({entry['query'] for entry in asked})} queries are understood", not refused, [], refused[:3])
        empty = {}
        for entry in asked:
            empty[entry["query"]] = empty.get(entry["query"], True) and entry.get("results") == 0
        allowed = [re.compile(pattern) for pattern in self.expect.get("nothing") or []]
        nothing = [query for query, none in empty.items() if none and not any(pattern.search(query) for pattern in allowed)]
        self.say("metrics", "each query has an answer", not nothing, self.expect.get("nothing") or [], nothing)
        asked_for = " ".join(empty)
        rule = next((rule for rule in self.scenario["rules"] if rule["alert"] == self.scenario["alert"]), None)
        log_rule = next((rule for rule in self.scenario["log_rules"] if rule["alert"] == self.scenario["alert"]), None)
        why = self.expect.get("rule_metrics_elsewhere")
        if rule:
            known = set(ask_series())
            names = {word for word in re.findall(r"[a-z_][a-z0-9_]{3,}|\bup\b", re.sub(r'"[^"]*"', "", rule["expr"])) if word in known or word == "up"}
            unread = sorted(name for name in names if not re.search(rf"\b{name}\b", asked_for))
            if self.expect.get("rule_metrics"):
                # The rule is about several, and this variant about one of them
                unread = [name for name in unread if name in self.expect["rule_metrics"]]
        else:
            names = set(re.findall(r'service="([a-z-]+)"', log_rule["expr"]))
            unread = [] if any(f'service="{name}"' in asked_for for name in names) else sorted(names)
        if why and unread:
            return self.say("metrics", f"the rule's own ({', '.join(unread)}) are not asked for: {why}", None)
        self.say("metrics", "the metrics of the alert's own rule are asked for", not unread, sorted(names), f"not asked for: {unread}")

    # ---- 5 ----
    def remedy(self, found):
        wanted = self.expect.get("remedy", "none")
        wanted = [] if wanted == "none" else wanted if isinstance(wanted, list) else [wanted]
        for entry in wanted:
            match = next((fix for fix in found["fixes"] if fix["action"] == entry["action"] and fix["check"] == entry["check"]), None)
            shown = [(fix["check"], fix["action"], fix["with"]) for fix in found["fixes"]]
            if not self.say("remedy", f"{entry['check']} offers {entry['action']}", bool(match), entry, shown):
                continue
            given = {key: value for key, value in match["with"].items() if key not in match["typed"]}
            self.say("remedy", "... for the right target", given == {key: str(value) for key, value in (entry.get("with") or {}).items()}, entry.get("with") or {}, given)
        surplus = [(fix["check"], fix["action"], fix["with"]) for fix in found["fixes"] if (fix["action"], fix["check"]) not in [(entry["action"], entry["check"]) for entry in wanted]]
        self.say("remedy", "no other button", not surplus, [], surplus)
        if self.expect.get("manual"):
            self.say("remedy", "instructions, and no field for a secret", found["manual"] and not any(fix["typed"] for fix in found["fixes"]), "manual instructions", found["manual"])
        self.refusals(found)

    def refusals(self, found):
        form = found["fixes"][0] if found["fixes"] else found["silence"]
        if not form:
            return self.say("refused", "nothing to press", None)
        count = lambda: rows("SELECT count(*) FROM handrail.commands")[0][0] if "database" not in (self.variant.get("without") or []) else None  # noqa: E731
        before, since = count(), time.time()
        fields = {**form["fields"], **{f"with[{name}]": str(value) for name, value in ((self.variant.get("fix") or {}).get("input") or {}).items()}}
        other_action = "power_off_pi" if form["action"] != "power_off_pi" else "restart_pi"
        tries = {"another action": {**fields, "key": other_action, "with[machine]": "worker3"},
                 "an older occurrence": {**fields, "occurrence": "2020-01-01T00:00:00.000000Z"},
                 "without the CSRF token": {key: value for key, value in fields.items() if key != "authenticity_token"}}
        if form["with"] and form["action"] != "silence_alert":
            name = next((key for key in form["with"] if key not in form["typed"]), None)
            if name:
                tries["another target"] = {**fields, f"with[{name}]": "worker1" if form["with"][name] != "worker1" else "worker3"}
        for what, sent in tries.items():
            status, _, _ = self.browser.ask("POST", form["path"], sent)
            self.say("refused", what, status == 422, 422, status)
        stranger = page.Browser()
        status, headers, _ = stranger.ask("POST", form["path"], fields)
        self.say("refused", "without a login", status in (302, 303, 422), "422, or to the login", status)
        changed = [event for event in world(f"/journal?since={since}") if event["kind"] == "kube_request" and event["method"] != "GET" and "kubectl" in event["agent"]]
        self.say("refused", "nothing ran", count() == before and not changed, before, [count(), changed])

    # ---- 6 ----
    def fix(self, found):
        fix = self.variant.get("fix")
        if not fix:
            return
        action = fix.get("action") or found["fixes"][0]["action"] if found["fixes"] else None
        form = next((entry for entry in found["fixes"] if entry["action"] == action), None)
        if not self.say("fix", "there is a button to press", bool(form), action or "a button", found["fixes"]):
            return
        since = time.time()
        inputs = fix.get("input") or {}
        SECRETS.write_text(json.dumps(fix.get("secrets") or [value for name, value in inputs.items() if name in ("key", "secret")]))
        # The page may have changed since, and its form with it
        now = next((entry for entry in self.read()["fixes"] if entry["action"] == action), form)
        fields = {**now["fields"], **{f"with[{name}]": str(value) for name, value in inputs.items()}}
        status, _, text = self.browser.ask("POST", form["path"], fields)
        link = re.search(r'data-poll="/commands/([0-9a-f-]{36})"', text)
        if not self.say("fix", f"{form['title'][:70]} starts", status == 200 and bool(link), "a command", f"{status} {page.parse(text).text()[:300]}"):
            return
        self.command = link.group(1)
        self.pressed = since

        def look():
            _, shown = self.browser.get(f"/commands/{self.command}", poll=True)
            state = shown.first("div", "state")
            return shown if state and "running" not in state.classes else None
        ended = wait(fix.get("within", 150), look)
        shown = ended or self.browser.get(f"/commands/{self.command}", poll=True)[1]
        state = [name for name in shown.first("div", "state").classes if name != "state"]
        wanted = fix.get("ends", "done")
        self.say("fix", f"it ends as {wanted} after {time.time() - since:.0f} s", state == [wanted], wanted, f"{state} {shown.text()[:700]}")
        for pattern in as_list(fix.get("command")):
            self.say("fix", f"it ran {pattern}", matches(pattern, shown.text()), pattern, shown.text()[:700])
        if fix.get("says"):
            self.say("fix", f"it says {fix['says']}", matches(fix["says"], shown.text()), fix["says"], shown.text()[:700])
        journal = [json.dumps(event) for event in world(f"/journal?since={since}")]
        for pattern in as_list(fix.get("arrives")):
            self.say("fix", f"it arrived: {pattern}", any(matches(pattern, line) for line in journal), pattern, journal[-12:])
        for item, name in (fix.get("vault") or {}).items():
            self.say("fix", f"the vault has the new value of {item}", world("/vault/holds", {"item": item, "password": str(inputs[name])})["same"], True, world("/vault"))
        status, evidence = self.browser.get(f"/commands/{self.command}/evidence")
        silent = [check.text() for check in evidence.all("div", "check") if "unknown" in check.classes and not (fix.get("silent") and matches(fix["silent"], check.text()))]
        self.say("fix", "the evidence beside it has answers", status == 200 and not silent, "no check without an answer", f"{status} {silent}")
        secrets = json.loads(SECRETS.read_text())
        if secrets:
            shown = sum(secret in text for secret in secrets for text in self.browser.seen)
            kept = rows("SELECT count(*) FROM handrail.commands WHERE position(:secret in commands::text) > 0", secret=secrets[0])[0][0]
            self.say("fix", "the secret is on no page and not in the database", not shown and not kept, "0 and 0", f"{shown} and {kept}")

    # ---- 7 ----
    def effect(self):
        after = self.variant.get("after") or {}
        for entry in after.get("by_hand") or []:
            answer = world("/fault", {"faults": [entry]})
            self.say("effect", f"by hand: {entry if isinstance(entry, str) else json.dumps(entry)}", answer.get("done") is True, True, answer)
        if after.get("resolved") is False:
            if after.get("checks") or after.get("next"):
                self.expect = {"checks": after.get("checks") or {}, **{key: after[key] for key in ("finding", "likely") if key in after}}
                settled = wait(after.get("within", 130), lambda: (lambda found: None if self.differences(found) or not self.offers(found, after) else found)(self.read()), every=3)
                found = settled or self.read()
                self.say("effect", "the checks see it", bool(settled), {"checks": after.get("checks"), "next": after.get("next")},
                         [self.differences(found), [(fix["check"], fix["action"]) for fix in found["fixes"]], found["finding"], {key: check["state"] for key, check in found["checks"].items()} or found["text"][:500]])
            return self.say("effect", f"the alert lasts longer: {after.get('why', 'it is not over by this')}", None)
        if "resolved" not in after:
            return
        since = time.time()
        gone = wait(after.get("within", 120), lambda: not any(alert["fingerprint"] == self.fingerprint for alert in self.alerts()))
        if not self.say("effect", f"the alert ends after {time.time() - since:.0f} s", bool(gone), "no alert", self.read()["finding"]):
            return
        if after.get("unlisted"):
            return self.say("effect", f"it is not under Resolved: {after['unlisted']}", None)
        listed = wait(20, lambda: self.browser.get("/?filter=closed")[1].first("a", "incident", href=f"/alerts/{self.fingerprint}"))
        self.say("effect", "it is under Resolved", bool(listed), self.fingerprint, bool(listed))
        found = self.read()
        self.say("effect", "opened again, it says so and offers nothing", "Resolved" in found["text"] and not found["fixes"] and not found["silence"], "nothing to press", found["fixes"])

    def offers(self, found, after):
        return "next" not in after or after["next"] in [fix["action"] for fix in found["fixes"]]

    # ---- 8 ----
    def itself(self):
        if not getattr(self, "command", None):
            return
        # The alert can end while the Pi of the database still restarts. Then Handrail waits 15 s before it asks
        # the database again, and saves the command when Prometheus reads its metrics next
        kept = wait(45, lambda: rows("SELECT action, state FROM handrail.commands WHERE id = :id AND state <> 'running'", id=self.command))
        wanted = (self.variant.get("fix") or {}).get("ends", "done")
        self.say("itself", "PostgreSQL has the command", bool(kept) and kept[0][1] == wanted, wanted, kept)
        if kept:
            query = urllib.parse.urlencode({"query": f'handrail_commands_total{{action="{kept[0][0]}",state="{kept[0][1]}"}}'})
            counted = wait(20, lambda: ask(f"http://prometheus:9090/api/v1/query?{query}")["data"]["result"])
            self.say("itself", "Prometheus counts it", bool(counted), "1", counted)

    def healthy(self):
        """No alert is expected: every page opens, and only Watchdog fires."""
        time.sleep(max(0, 45 - (time.time() - self.scenario["started"])))
        others = [alert["labels"] for alert in self.alerts() if alert["labels"]["alertname"] != "Watchdog"]
        self.say("healthy", "only Watchdog fires", not others and bool(self.alerts()), ["Watchdog"], others)
        # Prometheus asks Handrail for the first time a few seconds after it started
        pending = lambda: [alert["labels"] for alert in ask("http://prometheus:9090/api/v1/alerts")["data"]["alerts"] if alert["labels"]["alertname"] != "Watchdog"]  # noqa: E731
        wait(30, lambda: not pending())
        waiting = pending()
        self.say("healthy", "no rule is about to", not waiting, [], waiting)
        self.say("healthy", "sign in over HTTPS", self.browser.sign_in(os.environ["SIM_PASSWORD"]), True, False)
        for path in ("/", "/runs", "/settings"):
            status, shown = self.browser.get(path)
            self.say("healthy", f"{path} opens", status == 200, 200, f"{status} {shown.text()[:300]}")

    def run(self):
        print(f"{self.scenario.get('alert') or 'healthy'} / {self.scenario['variant']}: {self.variant.get('summary', '')}", flush=True)
        try:
            if self.variant.get("history"):
                suites.history(self)
            elif not self.scenario.get("alert"):
                self.healthy()
            elif not self.alert():
                pass
            elif self.variant.get("pages"):
                suites.pages(self)
            else:
                self.inbox()
                found = self.diagnosis()
                self.metrics()
                self.remedy(found)
                self.fix(found)
                self.effect()
                self.itself()
        except Exception as error:  # noqa: BLE001 - the report says what broke, and the next variant still runs
            import traceback
            traceback.print_exc()
            self.say("verifier", "it broke", False, "no error", repr(error))
        failed = sum(line["state"] == "FAILED" for line in self.lines)
        print(f"  {'FAILED' if failed else 'OK'}: {len(self.lines) - failed} of {len(self.lines)} in {time.time() - self.started:.0f} s", flush=True)
        report = {"alert": self.scenario.get("alert"), "variant": self.scenario["variant"], "failed": failed, "seconds": round(time.time() - self.started), "lines": self.lines,
                  "queries": sorted({(entry["to"], entry["query"], entry.get("results")) for entry in world("/taps") if entry.get("query") and entry["agent"].startswith("handrail")}, key=str)}
        pathlib.Path("/tmp/report.json").write_text(json.dumps(report, indent=1, default=str))
        return failed


def ask_series():
    return world("/series")


def as_list(value):
    return [] if value is None else value if isinstance(value, list) else [value]


def logs():
    """The log of the Handrail container on stdin: the button is in it, and the secret is not."""
    text = sys.stdin.read()
    secrets = json.loads(SECRETS.read_text()) if SECRETS.exists() else []
    leaked = any(secret in text for secret in secrets)
    pressed = SECRETS.exists()
    events = []
    for line in text.splitlines():
        try:
            events.append(json.loads(line))
        except ValueError:
            pass
    ended = [event for event in events if event.get("event") in ("command.done", "command.failed")]
    # A failure has to say where it happened and why
    told = ended and all(event.get("title") and event.get("by") and (event["event"] == "command.done" or event.get("failed_at") and event.get("error")) for event in ended)
    worked = not leaked and bool(events) and (not pressed or bool(told))
    if not worked or not BRIEF:
        print(f"  {'passed' if worked else 'FAILED'}  itself: its log {'names the button, and no secret' if pressed else 'has no secret'}{' BUT A SECRET IS IN IT' if leaked else ''}")
    errors = [json.dumps(event) for event in events if event.get("level") in ("error", "fatal") and event.get("event") != "command.failed"]
    if errors:
        print(f"  note    {len(errors)} errors in its log, the first: {errors[0][:400]}")
    return 0 if worked else 1


if __name__ == "__main__":
    # Under its name, so that suites.py and this are the same module
    sys.modules["verify.__main__"] = sys.modules["__main__"]
    from . import suites
    sys.exit(logs() if sys.argv[1:] == ["logs"] else min(Verification().run(), 100))
