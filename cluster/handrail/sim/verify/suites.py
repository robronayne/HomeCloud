"""What is not about one alert: the pages while something is away, and the History page."""
import json

from . import __main__ as walk


def pages(self):
    """Every page of the variant opens, and says what it cannot tell."""
    self.say("pages", "sign in over HTTPS", self.browser.sign_in(walk.os.environ["SIM_PASSWORD"]), True, False)
    for path, wanted in self.variant["pages"].items():
        path = path.replace(":alert", f"/alerts/{self.fingerprint}")

        def look():
            status, shown = self.browser.get(path)
            return status == 200 and all(walk.matches(pattern, shown.text()) for pattern in walk.as_list(wanted))
        works = walk.wait(40, look, every=2)
        status, shown = self.browser.get(path)
        self.say("pages", f"{path.replace(self.fingerprint or '-', '...')} opens", works, wanted, f"{status} {shown.text()[250:1700]}")
        offered = [fix["action"] for fix in walk.page.incident(shown)["fixes"]]
        self.say("pages", "... with no button without evidence", not set(offered) - set(self.variant.get("buttons") or []), self.variant.get("buttons") or [], offered)


def changes(shown):
    """The rows of the History page, as data."""
    section = shown.first("section", "changes")
    rows = []
    for row in section.all("details") if section else []:
        source, _, at = row.first("div", "change-meta").text().partition(" · ")
        outcome = row.first("span", "outcome")
        rows.append({"source": source, "at": at, "title": row.first("b").text(), "state": next(name for name in outcome.classes if name != "outcome"), "proof": row.first("pre").text()})
    return rows


def history(self):
    wanted = self.variant["history"]
    self.say("history", "sign in over HTTPS", self.browser.sign_in(walk.os.environ["SIM_PASSWORD"]), True, False)

    def differences(rows):
        return [row for row in wanted["shows"] if not any(all(walk.matches(value, found[key]) for key, value in row.items()) for found in rows)]
    # An empty feed is remembered for a minute, and Prometheus or Loki may have started after it
    rows = walk.wait(90, lambda: (lambda found: found if found and not differences(found) else None)(changes(self.browser.get("/runs")[1])), every=5) or changes(self.browser.get("/runs")[1])
    shown = self.browser.get("/runs")[1]
    for row in wanted["shows"]:
        self.say("history", f"{row['title']}: {row['state']}", row not in differences(rows), row, [{key: value for key, value in found.items() if key != "proof"} for found in rows])
    for text in wanted.get("hides") or []:
        self.say("history", f"nowhere: {text}", not walk.matches(text, json.dumps(rows) + shown.text()), "not there", [row for row in rows if walk.matches(text, json.dumps(row))])
    self.say("history", "one row for each thing that changes", len({(row["source"], row["title"]) for row in rows}) == len(rows), "no title twice", sorted(row["title"] for row in rows))
    revision = shown.first("article", "revision")
    self.say("history", "the newest commit is at the top", revision and walk.matches(wanted["commit"], revision.text()), wanted["commit"], revision and revision.text())
    self.say("history", "every feed answered", "Partial history" not in shown.text(), "no missing feed", shown.text()[:500])
    for name in ("failed", "success"):
        found = changes(self.browser.get(f"/runs?filter={name}")[1])
        self.say("history", f"the filter {name} shows only those", bool(found) and all(row["state"] == name for row in found), name, [row["state"] for row in found])
