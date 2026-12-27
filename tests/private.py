"""Visit one origin in both modes and restart on the same disposable profile."""

import os
import plistlib
import subprocess
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        login = "guest"
        for cookie in self.headers.get("Cookie", "").split("; "):
            if cookie in ("session=normal", "session=vein-private-22-login"):
                login = cookie.split("=")[1]

        # A cache hit in a later session would return the previous login.
        if self.path == "/cached":
            self.send_response(200)
            self.send_header("Cache-Control", "private, max-age=3600")
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(login.encode())
            return

        if self.path == "/vein-private-22-visit/download":
            self.send_response(200)
            self.send_header("Content-Disposition", 'attachment; filename="saved.txt"')
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(b"saved file")
            return

        private = self.path.startswith("/vein-private-22-visit")
        if not private and self.path not in ("/normal", "/saved"):
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        if self.path in ("/normal", "/vein-private-22-visit/login"):
            value = "vein-private-22-login" if private else "normal"
            self.send_header("Set-Cookie", f"session={value}; HttpOnly; Path=/; SameSite=Lax")
        self.end_headers()
        title = "vein-private-22-title" if private else self.path[1:]
        self.wfile.write(f"""<!doctype html><title>{title}</title>
            <script>
            const login = '{login}';
            if (location.pathname === '/normal') localStorage.test = 'normal';
            if (location.pathname.endsWith('/login')) localStorage.test = 'vein-private-22-storage';
            </script>""".encode())


with serve(Site) as url:
    command = ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Private.m"]
    env = dict(os.environ, VEIN_FIXTURE_URL=url)
    first = subprocess.run(command, env=env, stderr=subprocess.PIPE)
    # The launcher wraps the target and reports the signal as a test failure.
    if not first.returncode or b"Vein test failed (exit -9)" not in first.stderr:
        sys.stderr.buffer.write(first.stderr)
        sys.exit("Private test did not reach the forced restart")
    profile = Path(env["VEIN_TEST_HOME"]) / "Library/Application Support/Vein/profile.plist"
    records = plistlib.loads(profile.read_bytes())["records"]
    assert [item["url"] for item in records["history.visits"]] == [url + "normal"]
    assert records["session.snapshot"]["tabs"] == [url + "normal"]
    assert "vein-private-22" not in str(records)
    assert [item["url"] for item in records["bookmarks.items.v1"]] == [url + "saved"]
    assert (Path(env["VEIN_TEST_HOME"]) / "saved.txt").read_bytes() == b"saved file"
    subprocess.run(command, check=True, env=dict(env, VEIN_PRIVATE_RESTART="1"))
