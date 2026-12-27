"""Two launches against one disposable profile and one loopback server."""

import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler

from fixtures.serve import serve


class Pages(BaseHTTPRequestHandler):
    def do_GET(self):
        redirects = {"/enter": "/middle", "/middle": "/article"}
        if self.path in redirects:
            self.send_response(302)
            self.send_header("Location", redirects[self.path])
            self.end_headers()
            return

        if self.path == "/article":
            self.server.visits = getattr(self.server, "visits", 0) + 1
            page = f'<title>Café {self.server.visits}</title><iframe src="/frame"></iframe>'
        elif self.path == "/unfinished":
            page = '<title>Unfinished</title><img src="/pending">'
        elif self.path == "/pending":
            # The top level has committed, but cannot finish before Stop.
            threading.Event().wait(30)
            return
        else:
            page = f"<title>{self.path[1:]}</title>"
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(page.encode())


with tempfile.TemporaryDirectory() as home, serve(Pages) as url:
    for phase in ("visit", "restart"):
        subprocess.run(
            ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/HistoryTest.m"],
            env=dict(os.environ, VEIN_TEST_HOME=home, HISTORY_URL=url, HISTORY_PHASE=phase),
            check=True,
        )
