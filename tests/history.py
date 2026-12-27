"""Two launches against one disposable profile and one loopback server."""

import os
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from http.server import BaseHTTPRequestHandler

from fixtures.serve import serve


release = threading.Event()


class Pages(BaseHTTPRequestHandler):
    def do_GET(self):
        redirects = {"/enter": "/middle", "/middle": "/meta", "/last-hop": "/article"}
        if self.path in redirects:
            self.send_response(302)
            self.send_header("Location", redirects[self.path])
            self.end_headers()
            return

        if self.path == "/meta":
            page = '<meta http-equiv="refresh" content="0;url=/script">'
        elif self.path == "/script":
            # Cross two loopback hosts before the final HTTP redirect.
            target = f"http://localhost:{self.server.server_port}/onload"
            page = f'<script>location.replace("{target}")</script>'
        elif self.path == "/onload":
            target = f"http://127.0.0.1:{self.server.server_port}/last-hop"
            page = f"""<body onload="location.replace('{target}')">"""
        elif self.path == "/rewrite":
            page = """<title>Clean title</title><script>history.replaceState({}, '', '/clean')</script>"""
        elif self.path == "/untitled":
            page = '<a href="/link">Next</a>'
        elif self.path == "/long-title":
            page = "<title>" + "z" * 511 + "🌸x</title>"
        elif self.path == "/article":
            self.server.visits = getattr(self.server, "visits", 0) + 1
            page = f'<title>Café {self.server.visits}</title><iframe src="/frame"></iframe>'
        elif self.path == "/committed":
            page = '<title>Committed</title><img src="/held-image">'
        elif self.path in ("/held-image", "/provisional"):
            Path(home, self.path[1:]).touch()
            release.wait(30)
            page = "<title>Released</title>"
        elif self.path == "/release":
            release.set()
            page = "<title>Released</title>"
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
