"""Small HTTP plumbing on the standard library: servers, a forwarder, and a TCP relay."""
import http.client
import json
import select
import socket
import socketserver
import ssl
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Request:
    def __init__(self, handler, body):
        self.handler = handler
        self.method = handler.command
        self.target = handler.path
        split = urllib.parse.urlsplit(handler.path)
        self.path = urllib.parse.unquote(split.path)
        self.raw_query = split.query
        self.query = {name: values[-1] for name, values in urllib.parse.parse_qs(split.query, keep_blank_values=True).items()}
        self.headers = handler.headers
        self.host = (handler.headers.get("Host") or "").split(":")[0].lower()
        self.body = body
        self.client = handler.client_address[0]

    def json(self):
        return json.loads(self.body or b"{}")

    def form(self):
        return {name: values[-1] for name, values in urllib.parse.parse_qs(self.body.decode(), keep_blank_values=True).items()}

    def bearer(self):
        return (self.headers.get("Authorization") or "").removeprefix("Bearer ").strip()

    def stream(self, status=200, content_type="application/json"):
        """Starts a chunked answer, and returns a function that sends one piece of it."""
        handler = self.handler
        handler.send_response(status)
        handler.send_header("Content-Type", content_type)
        handler.send_header("Transfer-Encoding", "chunked")
        handler.end_headers()

        def send(data):
            if isinstance(data, str):
                data = data.encode()
            handler.wfile.write(b"%x\r\n%s\r\n" % (len(data), data))
            handler.wfile.flush()

        return send


class Quiet:
    """A server that does not mind when somebody hangs up in the middle of an answer."""

    def handle_error(self, request, address):
        if not isinstance(sys.exception(), (ConnectionError, TimeoutError, ssl.SSLError)):
            super().handle_error(request, address)


class Response:
    def __init__(self, status=200, body=b"", content_type="text/plain; charset=utf-8", headers=None):
        self.status = status
        self.body = body.encode() if isinstance(body, str) else body
        self.headers = list(headers or [])
        if content_type and not any(name.lower() == "content-type" for name, _ in self.headers):
            self.headers.append(("Content-Type", content_type))


def as_json(data, status=200):
    return Response(status, json.dumps(data), "application/json")


STREAMED = object()  # What an app returns after it used Request.stream


def serve(port, app, name, tls=None, connect=None):
    """Starts a server in a thread. app(Request) returns a Response, or STREAMED."""

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "sim"

        def log_message(self, *_):
            pass

        def handle_one(self):
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else b""
            try:
                answer = app(Request(self, body))
            except (BrokenPipeError, ConnectionResetError):
                self.close_connection = True
                return
            except Exception as error:  # noqa: BLE001 - one bad request must not end the simulator
                import traceback
                traceback.print_exc()
                answer = Response(500, f"The simulator failed: {error!r}")
            if answer is STREAMED:
                try:
                    self.wfile.write(b"0\r\n\r\n")
                except OSError:
                    pass
                self.close_connection = True
                return
            answer = answer or Response(404, "Not here")
            self.send_response(answer.status)
            for key, value in answer.headers:
                self.send_header(key, value)
            self.send_header("Content-Length", str(len(answer.body)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(answer.body)

        do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = handle_one

        def do_CONNECT(self):
            if not connect:
                return self.send_error(405)
            host, _, port_text = self.path.partition(":")
            # connect() says where a name really leads, or None for nowhere
            target = connect(host.lower(), int(port_text or 443))
            try:
                if not target:
                    raise OSError("not a place this proxy leads to")
                upstream = socket.create_connection(target, timeout=10)
            except OSError:
                return self.send_error(502)
            self.send_response(200, "Connection established")
            self.end_headers()
            pump(self.connection, upstream)
            self.close_connection = True

    class Server(Quiet, ThreadingHTTPServer):
        daemon_threads = True
        allow_reuse_address = True
        request_queue_size = 64

    server = Server(("0.0.0.0", port), Handler)
    if tls:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*tls)
        server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, name=name, daemon=True).start()
    return server


def pump(one, other):
    """Passes bytes both ways until either end closes."""
    try:
        while True:
            ready, _, _ = select.select([one, other], [], [], 300)
            if not ready:
                return
            for source in ready:
                data = source.recv(65536)
                if not data:
                    return
                (other if source is one else one).sendall(data)
    except OSError:
        return
    finally:
        other.close()


HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "proxy-authenticate", "content-length"}


def forward(request, host, port, extra=None, timeout=30):
    """Sends the request on, and returns (Response, raw body). Raises OSError when nothing answers."""
    connection = http.client.HTTPConnection(host, port, timeout=timeout)
    headers = {name: value for name, value in request.headers.items() if name.lower() not in HOP}
    headers.update(extra or {})
    try:
        connection.request(request.method, request.target, body=request.body or None, headers=headers)
        answer = connection.getresponse()
        body = answer.read()
        kept = [(name, value) for name, value in answer.getheaders() if name.lower() not in HOP]
        return Response(answer.status, body, content_type=None, headers=kept)
    finally:
        connection.close()


class Relay:
    """Passes a TCP port on to another host, and can be cut."""

    def __init__(self, port, host, target_port, name):
        self.cut = False
        self.open = set()
        relay = self

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                if relay.cut:
                    return
                try:
                    upstream = socket.create_connection((host, target_port), timeout=5)
                except OSError:
                    return
                relay.open.add(self.request)
                try:
                    pump(self.request, upstream)
                finally:
                    relay.open.discard(self.request)

        class Server(Quiet, socketserver.ThreadingTCPServer):
            daemon_threads = True
            allow_reuse_address = True

        self.server = Server(("0.0.0.0", port), Handler)
        threading.Thread(target=self.server.serve_forever, name=name, daemon=True).start()

    def set_cut(self, cut):
        self.cut = cut
        if cut:
            for connection in list(self.open):
                try:
                    connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
