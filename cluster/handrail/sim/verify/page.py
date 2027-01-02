"""Uses Handrail as a browser does: over HTTPS, with its cookies, and with the forms as the page has them."""
import http.client
import ssl
import urllib.parse
from html.parser import HTMLParser

VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}


class Node:
    def __init__(self, tag, attributes, parent=None):
        self.tag, self.attributes, self.parent = tag, attributes, parent
        self.children = []

    @property
    def classes(self):
        return (self.attributes.get("class") or "").split()

    def walk(self):
        for child in self.children:
            if isinstance(child, Node):
                yield child
                yield from child.walk()

    def all(self, tag=None, cls=None, **attributes):
        return [node for node in self.walk() if (tag is None or node.tag == tag) and (cls is None or cls in node.classes)
                and all(node.attributes.get(key) == value for key, value in attributes.items())]

    def first(self, tag=None, cls=None, **attributes):
        return next(iter(self.all(tag, cls, **attributes)), None)

    def text(self):
        return " ".join(" ".join(child.text() if isinstance(child, Node) else child for child in self.children).split())


class Parser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.root = self.now = Node("", {})

    def handle_starttag(self, tag, attributes):
        node = Node(tag, {key: value or "" for key, value in attributes}, self.now)
        self.now.children.append(node)
        if tag not in VOID:
            self.now = node

    def handle_startendtag(self, tag, attributes):
        self.now.children.append(Node(tag, {key: value or "" for key, value in attributes}, self.now))

    def handle_endtag(self, tag):
        node = self.now
        while node.parent and node.tag != tag:
            node = node.parent
        if node.tag == tag:
            self.now = node.parent

    def handle_data(self, data):
        self.now.children.append(data)


def parse(text):
    parser = Parser()
    parser.feed(text)
    return parser.root


class Browser:
    def __init__(self, port=8443, authority="/shared/tls/ca.crt"):
        self.port = port
        self.context = ssl.create_default_context(cafile=authority)
        self.cookies = {}
        # Every page that was served, to look for secrets in them
        self.seen = []

    def ask(self, method, path, form=None, poll=False):
        connection = http.client.HTTPSConnection("localhost", self.port, context=self.context, timeout=60)
        headers = {"User-Agent": "verifier", "Accept": "text/html"}
        if self.cookies:
            headers["Cookie"] = "; ".join(f"{key}={value}" for key, value in self.cookies.items())
        if poll:
            headers["X-Poll"] = "1"
        body = None
        if form is not None:
            body = urllib.parse.urlencode(form)
            headers.update({"Content-Type": "application/x-www-form-urlencoded", "Origin": f"https://localhost:{self.port}"})
        connection.request(method, path, body=body, headers=headers)
        answer = connection.getresponse()
        text = answer.read().decode(errors="replace")
        for cookie in answer.headers.get_all("Set-Cookie") or []:
            key, _, value = cookie.split(";")[0].partition("=")
            self.cookies[key] = value
        connection.close()
        self.seen.append(text)
        return answer.status, answer.headers, text

    def get(self, path, poll=False):
        status, _, text = self.ask("GET", path, poll=poll)
        return status, parse(text)

    def sign_in(self, password):
        _, page = self.get("/login")
        form = page.first("form", action="/login")
        status, headers, _ = self.ask("POST", "/login", {**values(form), "password": password})
        return status in (302, 303) and "/login" not in headers.get("Location", "")


def values(form):
    """What the browser would send: the inputs, and the first option of each list."""
    found = {node.attributes["name"]: node.attributes.get("value", "") for node in form.all("input") if node.attributes.get("name")}
    for select in form.all("select"):
        options = select.all("option")
        found[select.attributes["name"]] = options[0].attributes.get("value", options[0].text()) if options else ""
    return found


STATES = ("ok", "bad", "waiting", "unknown", "info", "loading")


def incident(page):
    """What an incident's page says, as data."""
    found = {"checks": {}, "likely": None, "graphs": {}, "map": [], "fixes": [], "silence": None, "finding": "", "guide": "", "manual": False}
    finding = page.first("div", "finding")
    if finding:
        found["finding"] = (finding.first("p") or finding).text()
        found["guide"] = " ".join(link.attributes.get("href", "") for link in finding.all("a"))
    topology = page.first("div", "topology")
    for vertex in topology.all(cls="vertex") if topology else []:
        found["map"].append({"name": vertex.first("b").text(), "status": vertex.first("small").text(),
                             "state": next((state for state in STATES if state in vertex.classes), None)})
    for probe in page.all("div"):
        key = probe.attributes.get("id", "")
        if not key.startswith("probe-"):
            continue
        key = key.removeprefix("probe-")
        check = probe.first("div", "check")
        if check:
            span = check.first("div").first("span")
            lines = check.first("pre")
            found["checks"][key] = {"state": next(state for state in STATES if state in check.classes), "label": check.first("b").text(),
                                    "text": span.text() if span else "", "lines": lines.text() if lines else ""}
        else:
            found["graphs"][key] = len(probe.all("svg"))
        if probe.first("div", "likely"):
            found["likely"] = key
        if probe.first("section", "rotation"):
            found["manual"] = "unavailable" in probe.first("section", "rotation").text()
    for form in page.all("form", "press"):
        fields = values(form)
        entry = {"path": form.attributes["action"], "fields": fields, "action": fields.get("key"), "check": fields.get("check"),
                 "with": {key[5:-1]: value for key, value in fields.items() if key.startswith("with[")}, "title": form.first("button").text(),
                 "typed": [node.attributes["name"][5:-1] for node in form.all("input") if "required" in node.attributes]}
        if entry["action"] == "silence_alert":
            found["silence"] = entry
        else:
            found["fixes"].append(entry)
    return found
