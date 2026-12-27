"""Loopback-only WebKit navigation fixture. No requests leave this server."""

import os
from contextlib import contextmanager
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

    def do_POST(self):
        self.connection.settimeout(20)
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        with (self.server.signals / "posts").open("a") as log:
            print(self.path, file=log)
        if self.path != "/submit":
            return self.send_error(404)
        self.stall()

    def stall(self):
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

    def do_GET(self):
        revisit = self.path in self.server.visited
        self.server.visited.add(self.path)
        if self.path == "/oncedrop" and revisit:
            (self.server.signals / "dropped").touch()
            self.close_connection = True
            return
        if self.path == "/drop":
            self.close_connection = True
            return
        if self.path in ("/redirect", "/cross", "/cancel"):
            target = "/b"
            if self.path != "/redirect":
                target = self.server.other + ("/pending" if self.path == "/cancel" else "/page-final")
            self.send_response(302)
            self.send_header("Location", target)
            self.end_headers()
            return
        if self.path == "/page-final":
            (self.server.signals / "redirected").touch()
            deadline = time.monotonic() + 15
            while not (self.server.signals / "commit").exists():
                if time.monotonic() >= deadline:
                    return
                time.sleep(0.01)
        if self.path == "/page-retry" and not (self.server.signals / "online").exists():
            (self.server.signals / "offline").touch()
            self.close_connection = True
            return
        if self.path in ("/stop", "/superseded", "/image", "/pending") or (
                self.path in ("/once", "/prior") and revisit):
            return self.stall()
        if self.path not in ("/a", "/b", "/c", "/once", "/oncedrop", "/busy") and not self.path.startswith("/p"):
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
        if self.path == "/busy":
            body += b'<img src="/image">'
        if self.path == "/page":
            body += b'<form method="post" action="/submit"><input name="sample" value="1"></form>'
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


@contextmanager
def origin(directory, other=None):
    with ThreadingHTTPServer(("127.0.0.1", 0), Pages) as server:
        server.back = False
        server.other = other
        server.signals = Path(directory)
        server.visited = set()
        server.visits = 0
        thread = threading.Thread(target=server.serve_forever, args=(0.05,))
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()
            thread.join()


with tempfile.TemporaryDirectory() as directory, origin(directory) as other, origin(directory, other) as base:
    env = dict(os.environ, VEIN_NAV_URL=base, VEIN_NAV_OTHER=other, VEIN_NAV_SIGNALS=directory)
    result = subprocess.call(sys.argv[1:], env=env)
    posts = Path(directory) / "posts"
    if not result and "tests/NavigationHistory.m" in sys.argv and (
            not posts.exists() or posts.read_text().splitlines() != ["/submit"]):
        sys.exit("Expected exactly one form submission")
    sys.exit(result)
