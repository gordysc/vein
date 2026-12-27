"""Visit one origin in both modes and restart on the same disposable profile."""

import os
import subprocess
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve
from privacy.check_artifacts import check_export, check_launch, check_private_records, check_recovery


class Site(BaseHTTPRequestHandler):
    restarted = False
    saved_visits = 0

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
        if not private and self.path not in ("/VeinRegular85", "/VeinExport85"):
            self.send_error(404)
            return
        if self.path == "/VeinExport85":
            Site.saved_visits += 1
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        seed_storage = ""
        if not self.restarted and self.path in ("/VeinRegular85", "/vein-private-22-visit/login"):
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


def check_saved(home, origin, *, clean):
    records = check_recovery(home / "Library/Application Support/Vein", cleared=False)
    if "vein-private-22" in str(records).lower():
        sys.exit("Private data found in decoded profile records.")
    identity = check_private_records(records, origin, clean=clean)
    try:
        files = ["saved.txt", "interrupted.txt"]
        if clean:
            files.append("clean.txt")
        if any((home / name).read_bytes() != b"saved file" for name in files):
            sys.exit("Unexpected saved download contents.")
    except OSError:
        sys.exit("Could not read saved downloads.")
    return identity


with serve(Site) as url:
    command = ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Private.m"]
    env = dict(os.environ, VEIN_FIXTURE_URL=url)
    env.pop("VEIN_PRIVATE_RESTART", None)
    home = Path(env["VEIN_TEST_HOME"])

    def launch(phase, restart=None):
        if restart:
            env["VEIN_PRIVATE_RESTART"] = restart
        result = subprocess.run(command, env=env, capture_output=True)
        check_launch(result, home, ["vein-private-22"], phase, interrupted=not restart,
                     output_only=["VeinRegular85", "VeinExport85"])
        if Site.saved_visits != 1:
            sys.exit("Unexpected request for the saved bookmark.")
        check_export(home / "export.html", url)

    launch("Private interruption")
    bookmark_id = check_saved(home, url, clean=False)
    Site.restarted = True
    launch("Private recovery and clean quit", "interrupted")
    if check_saved(home, url, clean=True) != bookmark_id:
        sys.exit("Saved bookmark identity changed across restart.")
    launch("Private clean restart", "clean")
