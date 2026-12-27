import io
import os
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import wave
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Handler(BaseHTTPRequestHandler):
    visits = 0
    submissions = 0
    partial_gets = 0
    visited = set()
    anchors = 0

    def partial(self):
        # Let WebKit commit the document before cutting off the chunked body.
        committed.clear()
        self.protocol_version = "HTTP/1.1"
        body = (b"<!doctype html><title>Partial</title><script>fetch('/committed')</script>"
                + b"<p>Load</p>" * 8192)
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"%x\r\n" % len(body) + body + b"\r\n")
        committed.wait(4)
        # An ordinary close can look like a successful end of body on
        # macOS 15. Reset only this fixture connection after the commit.
        self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        self.connection.close()
        self.close_connection = True

    def do_POST(self):
        if self.path == "/partial":
            return self.partial()
        if self.path in ("/303", "/307"):
            self.send_response(int(self.path[1:]))
            self.send_header("Location", "/result" + self.path)
            self.end_headers()
            return
        if self.path == "/result/307":
            self.respond(200, "text/html", b"<!doctype html><title>Retained POST</title>")
            return
        if self.path == "/success":
            Handler.submissions += 1
            self.respond(200, "text/html", b"<!doctype html><title>Submitted</title>")
            return
        self.close_connection = True

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/empty":
            return self.respond(204, "text/plain", b"")
        if path == "/committed":
            committed.set()
            return self.respond(204, "text/plain", b"")
        if path == "/partial":
            Handler.partial_gets += 1
            if Handler.partial_gets == 1:
                return self.partial()
            return self.respond(200, "text/html", b"<!doctype html><title>Complete</title>")
        if path.startswith("/once-"):
            if path in Handler.visited:
                self.close_connection = True
                return
            Handler.visited.add(path)
        if path == "/stall":
            done.wait(30)
            return
        if path == "/slow-image":
            release_image.wait(10)
            try:
                self.respond(200, "image/svg+xml", b'<svg xmlns="http://www.w3.org/2000/svg"/>')
            except (BrokenPipeError, ConnectionResetError):
                # The interrupted history traversal cancels the first image.
                pass
            return
        if path == "/release-image":
            release_image.set()
            self.respond(204, "text/plain", b"")
            return
        if path == "/drop" or (path in ("/h2", "/h8") and offline.exists()):
            self.close_connection = True
            return
        if path == "/silence.wav":
            data = io.BytesIO()
            with wave.open(data, "wb") as sound:
                sound.setparams((1, 1, 8000, 0, "NONE", ""))
                sound.writeframes(bytes([128]) * 8000)
            self.respond(200, "audio/wav", data.getvalue())
            return
        status = 200
        title = "First page"
        if path == "/recover":
            Handler.visits += 1
            title = f"Recovered {Handler.visits}"
        if path == "/unavailable":
            status = 503
            title = "Server supplied this body"
        body = f"<!doctype html><body>{title}<script>document.title = document.body.innerText</script>".encode()
        if path.startswith("/h"):
            body = f"<!doctype html><title>{path}</title>".encode()
        if path == "/anchor":
            Handler.anchors += 1
            body = f'<!doctype html><title>Anchor {Handler.anchors}</title><a href="#section">Section</a>'.encode()
        if path == "/h8":
            body += b'<form method="post" action="/success"><input name="a" value="1"></form>'
        if path == "/form":
            body = b'<!doctype html><title>Form</title><form method="post" action="/submit"><input name="a" value="1"></form>'
        if path == "/push":
            body = (b'<!doctype html><img src="/slow-image">'
                    b"<script>history.pushState({}, '', '/pushed')</script>")
        if path == "/result/303":
            body = b"<!doctype html><title>Redirected GET</title>"
        self.respond(status, "text/html; charset=utf-8", body)

    def respond(self, status, mime, body):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


done = threading.Event()
committed = threading.Event()
release_image = threading.Event()
with tempfile.TemporaryDirectory() as work, serve(Handler) as url, serve(Handler) as other:
    offline = Path(work) / "offline"
    try:
        env = dict(os.environ, VEIN_ERRORS_URL=url, VEIN_ERRORS_OTHER=other, VEIN_ERRORS_OFFLINE=str(offline))
        result = subprocess.call(sys.argv[1:], env=env)
        if not result and Handler.submissions != 1:
            sys.exit(f"Expected exactly one successful form submission, got {Handler.submissions}")
        sys.exit(result)
    finally:
        done.set()
        release_image.set()
