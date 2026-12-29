import hashlib
import http.server
import json
import ssl
import subprocess
import tempfile
import threading
from pathlib import Path

requests = []


class Mac(http.server.BaseHTTPRequestHandler):
    def respond(self, status, obj):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        requests.append(self.path)
        if self.path == "/api/ping":
            assert "X-Comic-Auth" not in self.headers
            self.respond(200, {"name": "Comic Viewer", "version": "1"})
        else:
            assert self.path == "/api/library"
            self.respond(200 if self.headers.get("X-Comic-Auth") == "A"*64 else 401, {})

    def do_POST(self):
        requests.append(self.path)
        assert self.path == "/api/pair"
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert body["deviceName"] == "Nintendo Switch"
        code = body["code"]
        status = {"111111": 401, "222222": 429}.get(code, 200)
        token = "A"*64 if code == "012345" else "bad"
        self.respond(status, {"name": "Comic Viewer", "token": token})


with tempfile.TemporaryDirectory() as folder:
    cert, key = Path(folder)/"cert.pem", Path(folder)/"key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                    "-subj", "/CN=Comic Viewer Local Sharing", "-keyout", key,
                    "-out", cert], check=True, stderr=subprocess.DEVNULL)
    pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest().upper()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    with http.server.HTTPServer(("127.0.0.1", 0), Mac) as server:
        server.socket = context.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        subprocess.run(["/tmp/client", f"127.0.0.1:{server.server_port}", pin],
                       check=True, timeout=30)
        server.shutdown()
        assert requests == ["/api/ping"] + ["/api/pair"]*4 + ["/api/library"]*2
