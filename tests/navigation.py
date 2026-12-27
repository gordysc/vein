"""Loopback-only WebKit navigation fixture. No requests leave this server."""

import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time


class Pages(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/drop":
            self.close_connection = True
            return
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/b")
            self.end_headers()
            return
        if self.path in ("/stop", "/superseded"):
            # Don't send headers. Only the client can end this pending load.
            name = self.server.signals / self.path[1:]
            name.touch()
            self.connection.settimeout(20)
            try:
                if self.connection.recv(1):
                    return
            except ConnectionResetError:
                pass
            name.with_suffix(".closed").touch()
            return
        if self.path not in ("/a", "/b", "/c"):
            self.send_error(404)
            return
        if self.path == "/b":
            self.server.back = True
        if self.path == "/a" and self.server.back:
            # A cached history traversal can complete without a request.
            (self.server.signals / "back").touch()
            while not (self.server.signals / "continue").exists():
                time.sleep(0.01)
        if self.path == "/c":
            self.server.back = False
            self.server.visits += 1
        body = (f"<!doctype html><title>{self.path}-{self.server.visits}</title>"
                '<a href="/redirect">Follow link</a>').encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


with tempfile.TemporaryDirectory() as directory:
    with ThreadingHTTPServer(("127.0.0.1", 0), Pages) as server:
        server.back = False
        server.signals = Path(directory)
        server.visits = 0
        thread = threading.Thread(target=server.serve_forever, args=(0.05,))
        thread.start()
        try:
            env = dict(os.environ, VEIN_NAV_URL=f"http://127.0.0.1:{server.server_port}",
                       VEIN_NAV_SIGNALS=directory)
            sys.exit(subprocess.call(sys.argv[1:], env=env))
        finally:
            server.shutdown()
            thread.join()
