#!/usr/bin/python3
"""Tells your phone when the whole cluster is silent. Installed by the heartbeat Ansible role.

Alertmanager sends a sign of life here every 5 minutes, all the way from Prometheus. While the
cluster works, it sends every other alert itself. When nothing has come for SILENT_MINUTES, this
sends one message, and another one when the cluster is back.

The ntfy of the cluster is down too by then, so the message goes to a topic on ntfy.sh. Whoever
knows the name of the topic can read it, so the name is random and the message says little.
"""

import http.server
import json
import os
import threading
import time
import urllib.request

PORT = int(os.environ.get("PORT", "9095"))
SILENT_SECONDS = float(os.environ.get("SILENT_MINUTES", "15")) * 60
# While the cluster stays silent
REMIND_SECONDS = float(os.environ.get("REMIND_HOURS", "24")) * 3600
CHECK_SECONDS = float(os.environ.get("CHECK_SECONDS", "30"))
NTFY_URL = os.environ.get("NTFY_URL", "https://ntfy.sh")
TOPIC_FILE = os.environ.get("TOPIC_FILE", "/etc/homecloud/heartbeat-topic")
STATE_FILE = os.environ.get("STATE_FILE", "/var/lib/homecloud/heartbeat-alerted")
METRICS_FILE = os.environ.get("METRICS_FILE", "/var/lib/homecloud/metrics/heartbeat.prom")


def log(message):
    print(message, flush=True)


def send(mark, title, message, priority):
    """The marks and priorities are those of "How They Are Written" in cluster/helm/ntfy/README.md. Returns whether ntfy.sh took it. The internet at home may be down as well."""
    with open(TOPIC_FILE) as file:
        topic = file.read().strip()
    # As JSON, because a header cannot hold the circle of the mark
    body = {"topic": topic, "title": f"{mark} {title}", "message": message, "priority": priority}
    request = urllib.request.Request(NTFY_URL, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=20):
            log(f"Sent: {title}")
            return True
    except OSError as error:
        log(f"Could not send \"{title}\": {error}")
        return False


class Watch:
    """The clock stands still while the PC sleeps, so waking up does not look like a silence."""

    def __init__(self):
        self.lock = threading.Lock()
        # A start counts as a sign of life. After a power cut the cluster needs a while too
        self.last = time.monotonic()
        # In a file, so that a restart in the middle of a silence does not send it all again
        self.alerted = os.path.exists(STATE_FILE)
        self.alerted_at = self.last
        self.back = False

    def beat(self):
        with self.lock:
            self.last = time.monotonic()
            if self.alerted:
                self.back = True
        try:
            with open(METRICS_FILE + ".new", "w") as file:
                file.write(f"homecloud_heartbeat_last_received_timestamp_seconds {int(time.time())}\n")
            os.chmod(METRICS_FILE + ".new", 0o644)
            os.replace(METRICS_FILE + ".new", METRICS_FILE)
        except OSError as error:
            log(f"Could not write the metrics: {error}")

    def check(self):
        with self.lock:
            now = time.monotonic()
            silent = now - self.last
            back = self.back
        if back:
            if send("🟢", "Cluster is back", "Nothing to do.", 2):
                with self.lock:
                    self.alerted = self.back = False
                if os.path.exists(STATE_FILE):
                    os.unlink(STATE_FILE)
        elif silent > SILENT_SECONDS and (not self.alerted or now - self.alerted_at > REMIND_SECONDS):
            log(f"No sign of life for {silent / 60:.0f} minutes")
            if send(
                "🔴 P1",
                "Cluster is silent",
                f"No sign of life for {silent / 60:.0f} minutes. No other alert can reach you either.",
                5,
            ):
                with self.lock:
                    self.alerted = True
                    self.alerted_at = now
                try:
                    with open(STATE_FILE, "w"):
                        pass
                except OSError as error:  # A full disk must not turn this into a message every minute
                    log(f"Could not remember that: {error}")


class Handler(http.server.BaseHTTPRequestHandler):
    timeout = 10
    watch = None

    def answer(self, status, text=""):
        self.send_response(status)
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text.encode())

    def do_POST(self):
        # What it says does not matter, only that it came
        self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 1 << 20))
        if self.path != "/heartbeat":
            return self.answer(404)
        self.watch.beat()
        self.answer(200)

    def do_GET(self):
        if self.path != "/":
            return self.answer(404)
        self.answer(200, f"Last sign of life {time.monotonic() - self.watch.last:.0f} seconds ago\n")

    def log_message(self, *_):
        pass


def main():
    Handler.watch = watch = Watch()
    server = http.server.ThreadingHTTPServer(("", PORT), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    log(f"Waiting for the cluster on port {PORT}")
    while True:
        time.sleep(CHECK_SECONDS)
        watch.check()


if __name__ == "__main__":
    main()
