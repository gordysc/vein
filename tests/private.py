"""Visit one origin in both modes and restart on the same disposable profile."""

import os
import plistlib
import subprocess
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve
from privacy.check_artifacts import check_launch


class Site(BaseHTTPRequestHandler):
    restarted = False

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
        seed_storage = ""
        if not self.restarted and self.path in ("/normal", "/vein-private-22-visit/login"):
            value = "vein-private-22-login" if private else "normal"
            self.send_header("Set-Cookie", f"session={value}; HttpOnly; Path=/; SameSite=Lax; Max-Age=3600")
            storage = "vein-private-22-storage" if private else "normal"
            seed_storage = f"localStorage.test = '{storage}';"
        self.end_headers()
        title = "vein-private-22-title" if private else self.path[1:]
        self.wfile.write(f"""<!doctype html><title>{title}</title>
            <script>
            const login = '{login}';
            {seed_storage}
            </script>""".encode())


with serve(Site) as url:
    command = ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Private.m"]
    env = dict(os.environ, VEIN_FIXTURE_URL=url)
    home = Path(env["VEIN_TEST_HOME"])
    first = subprocess.run(command, env=env, capture_output=True)
    check_launch(first, home, ["vein-private-22"], "Private interruption", interrupted=True)
    profile = home / "Library/Application Support/Vein/profile.plist"
    records = plistlib.loads(profile.read_bytes())["records"]
    assert [item["url"] for item in records["history.visits"]] == [url + "normal"]
    assert records["session.snapshot"]["windows"] == [{"selected": 0, "tabs": [url + "normal"]}]
    assert "vein-private-22" not in str(records)
    assert [item["url"] for item in records["bookmarks.items.v1"]] == [url + "saved"]
    assert (home / "saved.txt").read_bytes() == b"saved file"
    Site.restarted = True
    second = subprocess.run(command, env=dict(env, VEIN_PRIVATE_RESTART="1"), capture_output=True)
    check_launch(second, home, ["vein-private-22"], "Private restart")
