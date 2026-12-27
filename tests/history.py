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
image_started = threading.Event()
target_started = threading.Event()
image_done = threading.Event()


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
            page = f"""<img src="/slow-image"><script>
                fetch('/image-started').then(() => location.replace('{target}'))
                </script>"""
        elif self.path == "/image-started":
            image_started.wait(5)
            page = ""
        elif self.path == "/slow-image":
            # Hold the old document open until its replacement is in flight.
            image_started.set()
            target_started.wait(5)
            try:
                self.send_response(204)
                self.end_headers()
            except (BrokenPipeError, ConnectionResetError):
                pass  # WebKit may cancel the image when leaving the page.
            finally:
                image_done.set()
            return
        elif self.path == "/onload":
            target_started.set()
            image_done.wait(5)
            target = f"http://127.0.0.1:{self.server.server_port}/auto-form"
            page = f"""<script>history.replaceState({{}}, '', '/cleaned')</script>
                <body onload="location.replace('{target}')">"""
        elif self.path == "/auto-form":
            page = """<form action="/same"></form><script>document.forms[0].submit()</script>"""
        elif self.path.rstrip("?") == "/same":
            if getattr(self.server, "repeated", False):
                self.send_response(302)
                self.send_header("Location", "/last-hop")
                self.end_headers()
                return
            self.server.repeated = True
            page = "<script>location.replace(location.href)</script>"
        elif self.path == "/rewrite":
            page = """<title>Clean title</title><script>history.replaceState({}, '', '/clean')</script>"""
        elif self.path == "/untitled":
            page = '<a href="/link">Next</a>'
        elif self.path == "/edit":
            page = """<input autofocus onfocus="document.title='Editing'" oninput="location='/away'">"""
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
