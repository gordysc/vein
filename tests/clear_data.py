"""Use two loopback hosts and keep the same disposable profile across launches."""

import os
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve
from privacy.check_artifacts import check_launch


class Site(BaseHTTPRequestHandler):
    sequence = 0

    def do_GET(self):
        self.send_response(200)
        if self.path == "/cache.js":
            Site.sequence += 1
            self.send_header("Cache-Control", "public, max-age=3600")
            self.send_header("Content-Type", "text/javascript")
            self.end_headers()
            self.wfile.write(f"window.version = {Site.sequence};".encode())
            return
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b'<!doctype html><title>Ready</title><script src="/cache.js"></script>')


with tempfile.TemporaryDirectory() as home, serve(Site) as url:
    for phase in ("seed", "clear", "restart", "verify"):
        result = subprocess.run(
            ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/ClearData.m"],
            env=dict(os.environ, VEIN_TEST_HOME=os.path.realpath(home),
                     VEIN_FIXTURE_URL=url, CLEAR_PHASE=phase, VEIN_TEST_TIMEOUT="60"),
            capture_output=True,
        )
        check_launch(result, Path(home), ["VeinHistoryTrace21", "VeinSiteTrace21"],
                     f"Clear data test during {phase}", clearing=True)
