import gzip
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, status, body=b"", headers=None):
        self.send_response(status)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        if self.path == "/hello":
            self._send(200, b"hello\n", {"Content-Type": "text/plain", "X-Test": "yes"})
        elif self.path == "/json":
            self._send(200, b'{"a":1,"b":[2,3]}', {"Content-Type": "application/json"})
        elif self.path == "/redirect":
            self._send(302, b"", {"Location": "/hello"})
        elif self.path.startswith("/status/"):
            code = int(self.path.rsplit("/", 1)[1])
            self._send(code, ("status %d\n" % code).encode())
        elif self.path == "/slow":
            time.sleep(2)
            self._send(200, b"slow\n")
        elif self.path == "/gzip":
            body = gzip.compress(b"gzipped body\n")
            self._send(200, body, {"Content-Encoding": "gzip", "Content-Type": "text/plain"})
        else:
            self._send(404, b"nope\n")

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        payload = json.dumps({
            "method": self.command,
            "body": body.decode(),
            "contentType": self.headers.get("Content-Type"),
            "custom": self.headers.get("X-Custom"),
        }).encode()
        self._send(200, payload, {"Content-Type": "application/json"})


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_address[1]))
    f.flush()
server.serve_forever()
