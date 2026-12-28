"""Shows Prometheus how much each Tailscale device sends and receives.

Everything a device opens reaches the other services from this pod's address, so this is
the only place in the cluster where devices can be told apart.
"""
import http.client
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SOCKET = os.environ["TAILSCALE_SOCKET"]
PORT = int(os.environ["PORT"])

METRICS = {
    "tailnet_device_online": ("gauge", "1 if the device is connected to Tailscale"),
    "tailnet_device_direct": ("gauge", "1 if traffic goes straight to the device, 0 if through a Tailscale relay or idle"),
    "tailnet_device_received_bytes_total": ("counter", "Bytes the cluster received from the device"),
    "tailnet_device_sent_bytes_total": ("counter", "Bytes the cluster sent to the device"),
    "tailnet_device_address_info": ("gauge", "Where the device is connecting from"),
}


class LocalConnection(http.client.HTTPConnection):
    """HTTP over the Tailscale pod's own socket."""

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(5)
        self.sock.connect(SOCKET)


def read_status():
    connection = LocalConnection("local-tailscaled.sock")
    try:
        connection.request("GET", "/localapi/v0/status")
        response = connection.getresponse()
        if response.status != 200:
            raise OSError(f"Tailscale answered {response.status}")
        return json.loads(response.read())
    finally:
        connection.close()


def labels(**values):
    escaped = (f'{key}="{value}"' for key, value in
               ((k, str(v).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")) for k, v in values.items()))
    return "{" + ",".join(escaped) + "}"


def render(status):
    samples = {name: [] for name in METRICS}
    for peer in (status.get("Peer") or {}).values():
        # The name in the admin console, since many phones call themselves "localhost"
        name = (peer.get("DNSName") or "").split(".")[0] or peer.get("HostName") or "unknown"
        addresses = peer.get("TailscaleIPs") or [""]
        device = labels(device=name, os=peer.get("OS", ""), address=addresses[0])
        current = peer.get("CurAddr") or ""
        samples["tailnet_device_online"].append((device, int(bool(peer.get("Online")))))
        samples["tailnet_device_direct"].append((device, int(bool(current))))
        samples["tailnet_device_received_bytes_total"].append((device, peer.get("RxBytes", 0)))
        samples["tailnet_device_sent_bytes_total"].append((device, peer.get("TxBytes", 0)))
        if current:
            source = current.rsplit(":", 1)[0].strip("[]")
            samples["tailnet_device_address_info"].append((labels(device=name, source=source), 1))
    lines = []
    for name, (kind, text) in METRICS.items():
        lines += [f"# HELP {name} {text}", f"# TYPE {name} {kind}"]
        lines += [f"{name}{device} {value}" for device, value in samples[name]]
    return "\n".join(lines) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/metrics":
            self.send_error(404)
            return
        try:
            body = render(read_status()).encode()
        except (OSError, ValueError, http.client.HTTPException) as error:
            print(f"Cannot read the Tailscale status: {error}", flush=True)
            self.send_error(503)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass  # One line for every scrape is only noise


if __name__ == "__main__":
    ThreadingHTTPServer(("", PORT), Handler).serve_forever()
