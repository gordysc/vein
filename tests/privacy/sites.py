"""Serve two synthetic origins interactively or for one integration test."""

import os
import re
import subprocess
import sys
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from threading import Event

from check_artifacts import check_artifacts

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from fixtures.serve import serve


@contextmanager
def sites():
    page = (HERE / "page.html").read_bytes()

    class Site(BaseHTTPRequestHandler):
        def handle(self):
            try:
                super().handle()
            except (ConnectionResetError, BrokenPipeError):
                # The browser can cancel a speculative connection on close.
                pass

        def do_GET(self):
            if self.path == "/frame":
                body = b"""<!doctype html><title>Fixture frame</title>
                    <script>
                    const handlers = window.webkit?.messageHandlers;
                    const exposed = !!(handlers?.veinForm || handlers?.veinMedia);
                    parent.postMessage({ready: true, exposed}, 'PARENT');
                    </script>""".replace(b"PARENT", first[:-1].encode())
            elif self.path in ("/", "/VeinPrivate27", "/VeinClear27"):
                body = page.replace(b"OTHER_ORIGIN", second[:-1].encode())
            else:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

    with serve(Site) as first, serve(Site) as second:
        yield first, second


if __name__ == "__main__":
    with sites() as (a, b):
        if sys.argv[1:]:
            try:
                result = subprocess.run(sys.argv[1:], capture_output=True, env=dict(
                    os.environ, VEIN_PRIVACY_A=a, VEIN_PRIVACY_B=b))
            except OSError:
                sys.exit("Cannot launch the privacy fixture test.")
            check_artifacts(["VeinClear27", "VeinPrivate27"], [], result.stdout, result.stderr)
            if result.returncode:
                detail = re.search(rb"^Privacy check failed on line \d+[.]$", result.stderr, re.MULTILINE)
                sys.exit(detail[0].decode("ascii") if detail else "Privacy fixture launch failed.")
            sys.exit(0)
        print(f"Open {a} in a disposable profile. Press Ctrl-C here to stop.", flush=True)
        try:
            Event().wait()
        except KeyboardInterrupt:
            pass
