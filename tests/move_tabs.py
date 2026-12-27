"""Count real page requests through a move and a second launch."""

import os
import subprocess
import sys
import tempfile
import threading
from collections import Counter
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Pages(BaseHTTPRequestHandler):
    requests = Counter()
    release = threading.Event()

    def do_GET(self):
        self.requests[self.path] += 1
        if self.path == "/other":
            (Path(home) / "pending").touch()
            self.release.wait(25)
        elif self.path == "/release":
            self.release.set()
        elif self.path == "/retry" and not (Path(home) / "retry").exists():
            return
        body = (f"<!doctype html><title>{self.path}</title>"
                '<body style="height:4000px"><form><input id="entry"></form>').encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


with tempfile.TemporaryDirectory() as home, serve(Pages) as url:
    for phase in ("move", "restore"):
        subprocess.run(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/MoveTabs.m"],
                       env=dict(os.environ, VEIN_TEST_HOME=home, MOVE_URL=url, MOVE_PHASE=phase),
                       check=True)
        for path in ("/editor", "/source", "/other"):
            assert Pages.requests[path] == (1 if phase == "move" else 2), (phase, path)
