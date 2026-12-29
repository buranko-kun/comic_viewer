import hashlib
import http.server
import json
import ssl
import subprocess
import tempfile
import threading
from PIL import Image
from io import BytesIO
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
        elif self.headers.get("X-Comic-Auth") != "A"*64:
            self.respond(401, {})
        elif self.path == "/api/library?dir=folder_1":
            self.respond(200, {"groups": [], "comics": [
                {"id": "book-" + str(i), "title": "Café " + str(i), "pageCount": 32}
                for i in range(512)]})
        elif self.path == "/api/comic/book-0/pages":
            self.respond(200, {"count": 32, "progress": {"index": 7, "count": 32}})
        elif self.path == "/api/comic/offline/pages":
            self.respond(200, {"count": 2, "progress": {"index": 1}})
        elif self.path == "/api/comic/offline/page/1?w=1600" and requests.count(self.path)==1:
            self.respond(503, {})
        elif self.path in ("/api/comic/book-0/thumb","/api/comic/book-0/page/7?w=1600",
                           "/api/comic/offline/page/0?w=1600","/api/comic/offline/page/1?w=1600"):
            stream = BytesIO()
            Image.new("RGB", (400, 600), (255, 0, 0)).save(stream, "JPEG")
            self.send_response(200)
            self.send_header("Content-Length", str(stream.tell()))
            self.end_headers()
            self.wfile.write(stream.getvalue())
        else:
            assert self.path == "/api/library"
            self.respond(200, {"groups": [{"id":"folder_1","name":"Series","count":512}],
                               "comics": [], "scanning": True})

    def do_POST(self):
        requests.append(self.path)
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/api/comic/book-0/progress":
            import uuid
            assert self.headers["X-Comic-Auth"] == "A"*64
            assert body["index"] == 8 and body["sequence"] > 0
            assert body["readingSeconds"] == 20 and body["visitedPages"] == 3
            uuid.UUID(body["clientID"])
            self.respond(200, {"ok": True})
            return
        assert self.path == "/api/pair"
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
                       check=True, timeout=30, cwd=folder)
        server.shutdown()
        assert requests == ["/api/ping"] + ["/api/pair"]*4 + ["/api/library"]*2 + [
            "/api/library?dir=folder_1", "/api/comic/book-0/thumb", "/api/comic/book-0/pages",
            "/api/comic/book-0/page/7?w=1600", "/api/comic/book-0/progress",
            "/api/comic/offline/pages","/api/comic/offline/page/0?w=1600",
            "/api/comic/offline/page/1?w=1600","/api/comic/offline/pages",
            "/api/comic/offline/page/1?w=1600","/api/library"]
