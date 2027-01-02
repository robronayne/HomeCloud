"""Log lines, with the labels Fluent Bit gives them in the cluster. Sent to Loki when the stack has one."""
import http.client
import json
import time


class Logs:
    def __init__(self, world, host="loki", port=3100):
        self.world = world
        self.host, self.port = host, port
        self.waiting = []
        self.written = 0
        self.reachable = None

    def write(self, labels, text, at=None):
        with self.world.lock:
            self.waiting.append((dict(labels), time.time() if at is None else at, str(text)))

    def kernel(self, machine, text, at=None):
        """What Linux says: in the journal of the machine, and in Loki."""
        at = time.time() if at is None else at
        machine.kernel.append((at, text))
        machine.kernel.sort()
        self.write({"service": "kernel", "node": machine.name, "job": "journal"}, text, at)

    def access(self, client, host, method, path, status, started, page=None):
        """One request, as Traefik writes it."""
        line = {"ClientHost": client, "DownstreamStatus": status, "Duration": int((time.time() - started) * 1e9), "RequestHost": page or host,
                "RequestMethod": method, "RequestPath": path, "RequestProtocol": "HTTP/2.0", "RouterName": "websecure@kubernetes",
                "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(started))}
        ordered = json.dumps(line, separators=(",", ":"))
        self.write({"service": "traefik", "job": "access", "namespace": "kube-system", "node": "master"}, ordered, started)

    def flush(self):
        """Sends what waits, oldest first, so that Loki takes lines from the past too."""
        with self.world.lock:
            batch, self.waiting = self.waiting, []
        if not batch:
            return
        streams = {}
        for labels, at, text in sorted(batch, key=lambda entry: entry[1]):
            streams.setdefault(json.dumps(labels, sort_keys=True), []).append([str(int(at * 1e9)), text])
        body = json.dumps({"streams": [{"stream": json.loads(key), "values": values} for key, values in streams.items()]})
        try:
            connection = http.client.HTTPConnection(self.host, self.port, timeout=5)
            connection.request("POST", "/loki/api/v1/push", body=body, headers={"Content-Type": "application/json"})
            answer = connection.getresponse()
            text = answer.read().decode(errors="replace")
            connection.close()
            if answer.status >= 500:
                raise OSError("Loki is still starting")
            if answer.status >= 300:
                print(f"Loki refused {len(batch)} lines: {answer.status} {text[:300]}", flush=True)
            self.written += len(batch)
            self.reachable = True
        except OSError:
            # No Loki in this stack, or not yet. Keep the newest for when it comes
            self.reachable = False
            with self.world.lock:
                self.waiting = (batch + self.waiting)[-20000:]
