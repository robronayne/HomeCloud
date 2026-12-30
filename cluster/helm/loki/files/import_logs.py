"""Copies new log files from a Garage bucket into Loki, and has Garage delete old ones.

Files are named <job>/<date>/<time>.log and hold one JSON object per line.
"""
import hashlib
import hmac
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone

ENDPOINT = os.environ["GARAGE_ENDPOINT"]
REGION = os.environ["GARAGE_REGION"]
BUCKET = os.environ["GARAGE_BUCKET"]  # Where the scrapers save their logs
LOKI_BUCKET = os.environ["LOKI_BUCKET"]  # Where Loki keeps its own data
SERVICE = os.environ["SERVICE"]
ACCESS_KEY = os.environ["GARAGE_ACCESS_KEY"]
SECRET_KEY = os.environ["GARAGE_SECRET_KEY"]
LOKI_URL = os.environ["LOKI_URL"]
INTERVAL = int(os.environ["INTERVAL_SECONDS"])
RETENTION_DAYS = int(os.environ["FILE_RETENTION"].removesuffix("d"))
STATE_FILE = os.environ["STATE_FILE"]

S3_NS = "{http://s3.amazonaws.com/doc/2006-03-01/}"
RETRY_SECONDS = 15
# A power cut can lose the last lines Loki received, so each start repeats recent files.
# Loki ignores lines it already has.
REPEAT_ON_START = timedelta(hours=2)
FLUSH_IF_OLDER = timedelta(hours=1)


def garage(method="GET", bucket=BUCKET, key="", params=None, body=b""):
    """Send a signed request (AWS Signature Version 4) and return the body."""
    host = urllib.parse.urlsplit(ENDPOINT).netloc
    path = urllib.parse.quote(f"/{bucket}/{key}" if key else f"/{bucket}")
    query = urllib.parse.urlencode(sorted((params or {}).items()), quote_via=urllib.parse.quote, safe="")
    now = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    body_hash = hashlib.sha256(body).hexdigest()
    scope = f"{now[:8]}/{REGION}/s3/aws4_request"
    signed = "host;x-amz-content-sha256;x-amz-date"
    request = (f"{method}\n{path}\n{query}\nhost:{host}\nx-amz-content-sha256:{body_hash}\n"
               f"x-amz-date:{now}\n\n{signed}\n{body_hash}")
    to_sign = f"AWS4-HMAC-SHA256\n{now}\n{scope}\n{hashlib.sha256(request.encode()).hexdigest()}"
    signature = f"AWS4{SECRET_KEY}".encode()
    for part in scope.split("/") + [to_sign]:
        signature = hmac.new(signature, part.encode(), hashlib.sha256).digest()
    headers = {
        "x-amz-content-sha256": body_hash,
        "x-amz-date": now,
        "Authorization": f"AWS4-HMAC-SHA256 Credential={ACCESS_KEY}/{scope}, "
                         f"SignedHeaders={signed}, Signature={signature.hex()}",
    }
    url = f"{ENDPOINT}{path}" + (f"?{query}" if query else "")
    request = urllib.request.Request(url, data=body or None, headers=headers, method=method)
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.read()


def expire_files():
    """Have Garage delete the scrapers' files after RETENTION_DAYS. It checks once a day."""
    rule = ("<LifecycleConfiguration><Rule><ID>old-logs</ID><Status>Enabled</Status><Filter></Filter>"
            f"<Expiration><Days>{RETENTION_DAYS}</Days></Expiration></Rule></LifecycleConfiguration>")
    garage("PUT", params={"lifecycle": ""}, body=rule.encode())


def prepare():
    """Wait for Garage, create the bucket Loki stores its data in, and set when files expire.

    Runs before Loki, which stops if it cannot find its bucket.
    """
    while True:
        try:
            garage("HEAD", LOKI_BUCKET)
            break
        except OSError as error:
            if getattr(error, "code", None) == 404:
                garage("PUT", LOKI_BUCKET)
                print(f"Created the bucket {LOKI_BUCKET}", flush=True)
                break
            print(f"Waiting for Garage: {error}", flush=True)
            time.sleep(RETRY_SECONDS)
    try:
        expire_files()
    except OSError as error:
        # Loki works without it, and the next start tries again
        print(f"Could not set when old files are deleted: {error}", flush=True)


def list_files():
    """Return (upload time, key) for every log file, oldest first."""
    files, params = [], {"list-type": "2"}
    while True:
        page = ET.fromstring(garage(params=params))
        for item in page.iter(f"{S3_NS}Contents"):
            key = item.findtext(f"{S3_NS}Key")
            if key.endswith(".log"):
                files.append((item.findtext(f"{S3_NS}LastModified"), key))
        token = page.findtext(f"{S3_NS}NextContinuationToken")
        if not token:
            return sorted(files)
        params["continuation-token"] = token


def parse_time(text):
    """Read a UTC time in either the bucket's format or the scrapers'."""
    return datetime.fromisoformat(text.replace("Z", "+00:00")).replace(tzinfo=timezone.utc)


def to_streams(job, uploaded, text):
    """Group the lines of one file by level, in the format Loki accepts."""
    streams = {}
    for number, line in enumerate(text.splitlines()):
        if not line.strip():
            continue
        level, when = "UNKNOWN", parse_time(uploaded)
        try:
            entry = json.loads(line)
            level, when = str(entry["level"]), parse_time(entry["timestamp"])
        except (ValueError, KeyError, TypeError, AttributeError):
            pass  # Keep lines that are not in the scrapers' format, at the upload time
        # The line number keeps lines from the same second in order
        nanoseconds = int(when.timestamp()) * 10**9 + number
        streams.setdefault(level, []).append([str(nanoseconds), line])
    return [{"stream": {"service": SERVICE, "job": job, "level": level}, "values": values}
            for level, values in streams.items()]


def push(streams):
    """Send lines to Loki."""
    request = urllib.request.Request(
        f"{LOKI_URL}/loki/api/v1/push",
        data=json.dumps({"streams": streams}).encode(),
        headers={"Content-Type": "application/json"},
    )
    try:
        urllib.request.urlopen(request, timeout=30).close()
    except urllib.error.HTTPError as error:
        if error.code != 400:
            raise
        # Loki keeps the lines it can and refuses the rest, so retrying would not help.
        # Expected for repeated files that are older than what Loki already has.
        print(f"Loki refused some lines: {error.read().decode().strip()[:300]}", flush=True)


def flush():
    """Make Loki write its recent logs to disk.

    Searches look for lines older than about 3 hours only on disk, so without this,
    older files would stay hidden until Loki wrote them by itself.
    """
    urllib.request.urlopen(urllib.request.Request(f"{LOKI_URL}/flush", method="POST"), timeout=30).close()


def load_state():
    """Return the (upload time, key) of the last imported file."""
    try:
        with open(STATE_FILE) as file:
            return tuple(json.load(file))
    except (FileNotFoundError, ValueError):
        return ("", "")  # First start, or cut off by a power cut: import everything


def save_state(state):
    temporary = f"{STATE_FILE}.tmp"
    with open(temporary, "w") as file:
        json.dump(state, file)
        file.flush()
        os.fsync(file.fileno())
    os.replace(temporary, STATE_FILE)


def main():
    done = load_state()
    if done[0]:
        since = parse_time(done[0]) - REPEAT_ON_START
        done = (since.strftime("%Y-%m-%dT%H:%M:%S"), "")
    while True:
        try:
            new = [file for file in list_files() if file > done]
            for uploaded, key in new:
                streams = to_streams(key.split("/")[0], uploaded, garage(key=key).decode(errors="replace"))
                if streams:
                    push(streams)
                done = (uploaded, key)
                save_state(done)
            if new:
                if datetime.now(timezone.utc) - parse_time(new[0][0]) > FLUSH_IF_OLDER:
                    flush()
                print(f"Imported {len(new)} files, up to {done[1]}", flush=True)
            time.sleep(INTERVAL)
        except (OSError, ET.ParseError) as error:
            print(f"Will retry: {error}", flush=True)
            time.sleep(RETRY_SECONDS)


if __name__ == "__main__":
    prepare() if "--prepare" in sys.argv else main()
