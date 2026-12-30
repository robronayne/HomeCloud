"""Tells Prometheus when keys in the vault last changed, so it can warn before they expire.

Only names and dates leave this container, never a key.
"""
import json
import os
import urllib.parse
import urllib.request
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer

ITEMS = os.environ["ITEMS"].split(",")
METRIC = "homecloud_key_changed_timestamp_seconds"


def changed_at(item):
    url = "http://127.0.0.1:8087/object/item/" + urllib.parse.quote(item)
    with urllib.request.urlopen(url, timeout=8) as response:
        data = json.load(response)["data"]
    # Empty until the password is changed for the first time. The date of the last edit is
    # no use, since a new name or note counts as an edit too.
    date = data["login"].get("passwordRevisionDate") or data["creationDate"]
    return datetime.fromisoformat(date).timestamp()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        lines, status = [f"# TYPE {METRIC} gauge"], 200
        for item in ITEMS:
            try:
                lines.append(f'{METRIC}{{item="{item}"}} {changed_at(item):.0f}')
            except Exception as error:
                # Only the type, since the message could contain part of the item
                print(f"ERROR Cannot read {item}: {type(error).__name__}", flush=True)
        if len(lines) == 1:
            status = 500
        body = ("\n".join(lines) + "\n").encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    HTTPServer(("", 8088), Handler).serve_forever()
