"""The websites that the infrastructure talks to. ipinfo.io says where a request came from, ntfy.sh keeps what it
is sent, and AWS remembers which backups arrived. While /tmp/aws-refuses exists, AWS says that the key is wrong."""
import hashlib, http.server, json, os, socket, ssl, threading, time, urllib.parse, uuid

HOME, VPN = "198.51.100.7", "203.0.113.50"  # Addresses for examples, which belong to nobody
messages, backups = [], {}
parts = {}  # AWS takes big files in parts: the sizes of those that arrived, for each upload
REFUSED = "<Error><Code>InvalidAccessKeyId</Code><Message>The simulated key is not valid</Message></Error>"

class Web(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self, text, code=200, **headers):
        body = text.encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def tailscale(self):
        """Tailscale also tries the usual ports of its servers, and keeps the connection open."""
        self.close_connection = True
        with socket.create_connection(("127.0.0.1", 8080)) as other:
            other.sendall(f"{self.requestline}\r\n{self.headers}".encode())
            def copy(read, write):
                try:
                    while part := read(65536):
                        write(part)
                except OSError:
                    pass
                finally:
                    try:
                        other.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
            threading.Thread(target=copy, args=(self.rfile.read1, other.sendall), daemon=True).start()
            copy(other.recv, self.connection.sendall)

    def do_GET(self):
        site = self.headers.get("Host", "").split(":")[0]
        if site == "login.sim":
            return self.tailscale()
        address = VPN if self.client_address[0].startswith("10.2.0.") else HOME
        if site == "ipinfo.io":
            self.answer(address + "\n" if self.path == "/ip" else json.dumps({"ip": address, "country": "US", "city": "Simulation"}))
        elif self.path == "/sim/messages":
            self.answer(json.dumps(messages))
        elif self.path == "/sim/backups":
            self.answer(json.dumps(backups))
        else:
            self.answer("ok\n")

    def do_POST(self):
        if self.headers.get("Host", "").split(":")[0] == "login.sim":
            return self.tailscale()
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode(errors="replace")
        site = self.headers.get("Host", "")
        if site.endswith(".amazonaws.com"):
            return self.big_file(site)
        try:
            sent = json.loads(body) if self.path == "/" else {}
        except ValueError:
            sent = {}
        # ntfy takes the topic and the title from JSON as well
        messages.append({"path": "/" + sent["topic"], "title": sent.get("title"), "body": sent.get("message", "")[:2000]} if "topic" in sent
                        else {"path": self.path, "title": self.headers.get("Title"), "body": body[:2000]})
        self.answer(json.dumps({"id": str(len(messages)), "event": "message"}))

    def body(self):
        """Piece by piece. A file that is sent through a proxy comes in chunks, each with its size before it."""
        chunked = "chunked" in self.headers.get("Transfer-Encoding", "")
        while True:
            left = whole = int(self.rfile.readline().split(b";")[0], 16) if chunked else int(self.headers.get("Content-Length") or 0)
            while left > 0 and (part := self.rfile.read(min(left, 1 << 20))):
                left -= len(part)
                yield part
            if not chunked:
                return
            if whole:
                self.rfile.readline()
                continue
            while self.rfile.readline().strip():  # What may follow the last chunk
                pass
            return

    def big_file(self, site):
        """The start and the end of a file that comes in parts."""
        path, _, query = self.path.partition("?")
        upload = urllib.parse.parse_qs(query).get("uploadId", [""])[0]
        if os.path.exists("/tmp/aws-refuses"):
            return self.answer(REFUSED, 403)
        if not upload:
            upload = uuid.uuid4().hex
            parts[upload] = {}
            return self.answer(f"<InitiateMultipartUploadResult><Key>{path[1:]}</Key><UploadId>{upload}</UploadId></InitiateMultipartUploadResult>")
        if upload not in parts:
            return self.answer("<Error><Code>NoSuchUpload</Code></Error>", 404)
        backups[site + path] = {"bytes": sum(parts.pop(upload).values()), "at": int(time.time())}
        self.answer(f'<CompleteMultipartUploadResult><Key>{path[1:]}</Key><ETag>"{upload}"</ETag></CompleteMultipartUploadResult>')

    def do_DELETE(self):
        parts.pop(urllib.parse.parse_qs(self.path.partition("?")[2]).get("uploadId", [""])[0], None)
        self.answer("", 204)

    def do_PUT(self):
        site = self.headers.get("Host", "")
        if not site.endswith(".amazonaws.com"):
            return self.do_POST()
        size, checksum = 0, hashlib.md5()
        for part in self.body():
            size += len(part)
            checksum.update(part)
        if os.path.exists("/tmp/aws-refuses"):
            return self.answer(REFUSED, 403)
        path, _, query = self.path.partition("?")
        query = urllib.parse.parse_qs(query)
        if "uploadId" in query:
            parts.setdefault(query["uploadId"][0], {})[query["partNumber"][0]] = size
        else:
            backups[site + path] = {"bytes": size, "at": int(time.time())}
        self.answer("", ETag=f'"{checksum.hexdigest()}"')

    def log_message(self, *_):
        pass

class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

plain, secure = Server(("0.0.0.0", 80), Web), Server(("0.0.0.0", 443), Web)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/login/internet/web.crt", "/login/internet/web.key")
# The handshake happens in the thread of the request, so that a silent client holds up nobody
secure.socket = context.wrap_socket(secure.socket, server_side=True, do_handshake_on_connect=False)
threading.Thread(target=plain.serve_forever, daemon=True).start()
secure.serve_forever()
