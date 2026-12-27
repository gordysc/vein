"""Use two loopback hosts and keep the same disposable profile across launches."""

import os
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve
from privacy.check_artifacts import check_launch, check_recovery


class Site(BaseHTTPRequestHandler):
    sequence = 0
    pages = Counter()

    def do_GET(self):
        self.send_response(200)
        if self.path == "/cache.js":
            Site.sequence += 1
            self.send_header("Cache-Control", "public, max-age=3600")
            self.send_header("Content-Type", "text/javascript")
            self.end_headers()
            self.wfile.write(f"window.version = {Site.sequence};".encode())
            return
        Site.pages[self.path if self.path in ("/", "/cached", "/check") else "other"] += 1
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b'<!doctype html><title>Ready</title><script src="/cache.js"></script>')


with tempfile.TemporaryDirectory() as home, serve(Site) as url:
    directory = Path(home) / "Library/Application Support/Vein"
    # Only explicit visits and the selected startup page may load. The
    # cache probe has its own assertions in ClearData.m.
    for phase, pages in (("seed", ["/"]), ("clear", ["/", "/cached", "/", "/check"]),
                         ("restart", ["/", "/"]), ("verify", ["/"])):
        Site.pages.clear()
        result = subprocess.run(
            ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/ClearData.m"],
            env=dict(os.environ, VEIN_TEST_HOME=os.path.realpath(home),
                     VEIN_FIXTURE_URL=url, CLEAR_PHASE=phase, VEIN_TEST_TIMEOUT="60"),
            capture_output=True,
        )
        check_launch(result, Path(home), ["VeinHistoryTrace21", "VeinSiteTrace21", "VeinQuery85"],
                     f"Clear data test during {phase}", clearing=True)
        if Site.pages != Counter(pages):
            sys.exit(f"Unexpected page requests during {phase}.")
        if phase in ("seed", "clear"):
            check_recovery(directory, cleared=phase == "clear")
        if phase == "clear":
            # Exercise the documented recovery path before any new writes.
            # The restart phase must still find the bookmark and no history.
            try:
                shutil.copyfile(directory / "recovery.plist", directory / "profile.plist")
            except OSError:
                sys.exit("Cannot restore the disposable recovery copy.")
