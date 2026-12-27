"""Run normal exits and abrupt restarts in the same disposable profile."""

import os
import plistlib
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Pages(BaseHTTPRequestHandler):
    requests = []
    release = threading.Event()

    def log_message(self, *args):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.do_GET()

    def do_GET(self):
        self.requests.append((self.command, self.path))
        if self.path == "/history" and self.requests.count(("GET", "/history")) > 1:
            (self.server.home / "back-pending").touch()
            self.release.wait(30)
            return
        if self.path == "/slow-image":
            self.release.wait(30)
            return
        if self.path == "/offline" and self.requests.count(("GET", "/offline")) > 1:
            return
        redirects = {"/302": (302, "/result302"), "/303": (303, "/result303"),
                     "/307": (307, "/result307"), "/clear-redirect": (302, "/cleared")}
        if self.path in redirects:
            code, dest = redirects[self.path]
            self.send_response(code)
            self.send_header("Location", dest)
            self.end_headers()
            return
        body = f"<!doctype html><title>{self.path}</title>"
        if self.path == "/stream":
            body += '<img src="/slow-image">'
        if self.path in ("/post303", "/post307"):
            body += f"""<form method=post action=/{self.path[-3:]}><input name=value value=fixture></form>
                        <script>document.forms[0].submit()</script>"""
        if self.path == "/form":
            body += """<form method=post action=/submitted><input name=value value=body-secret></form>
                       <script>document.forms[0].submit()</script>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body.encode())


def exercise(home, origin):
    def launch(phase):
        print("Session phase", phase, flush=True)
        args = [origin + "/external"] if phase.startswith("cold") else []
        subprocess.run(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/SessionTest.m", *args],
                       env=dict(os.environ, VEIN_TEST_HOME=str(home), SESSION_PHASE=phase,
                                SESSION_URL=origin), check=True)

    profile = home / "Library/Application Support/Vein/profile.plist"
    key = "session.snapshot"

    def records():
        return plistlib.loads(profile.read_bytes())["records"]

    launch("navigations")
    Pages.release.set()
    assert ("GET", "/slow-image") in Pages.requests
    assert [method for method, path in Pages.requests if path == "/result303"] == ["GET"]
    assert [method for method, path in Pages.requests if path == "/result307"] == ["POST"]
    launch("limit")
    launch("seed")
    saved = records()[key]
    front = {"selected": 2, "tabs": [origin + path for path in ("/three", "/one", "/two")]}
    middle = {"selected": 0, "tabs": [origin + "/middle", origin + "/background"]}
    back = {"selected": 0, "tabs": [origin + "/back"]}
    assert saved == {"version": 2, "clean": True, "windows": [front, middle, back]}
    launch("interrupt")
    assert records()[key] == dict(saved, clean=False)
    launch("restore")
    assert records()[key] == dict(saved, clean=False)
    assert [method for method, path in Pages.requests if path == "/submitted"] == ["POST"]
    Pages.requests.clear()
    launch("discard")
    assert key not in records() and not Pages.requests
    launch("reopen")
    assert key not in records()
    launch("disable")
    assert key not in records()
    launch("fresh")

    data = plistlib.loads(profile.read_bytes())
    data["records"]["session.restoreOnStartup"] = True
    legacy = dict(front, version=1, clean=True)
    data["records"][key] = legacy
    profile.write_bytes(plistlib.dumps(dict(data, version=1)))
    launch("legacy")
    assert key not in records()  # Explicitly closed the final window.
    for phase in ("cold-clean", "cold-restore", "pending-restore", "pending-discard"):
        data["records"][key] = dict(saved, clean=phase == "cold-clean")
        profile.write_bytes(plistlib.dumps(data))
        Pages.requests.clear()
        launch(phase)
        assert Pages.requests.count(("GET", "/external")) == 1
        assert key not in records()

    Pages.requests.clear()
    data["records"][key] = dict(saved, clean=False)
    profile.write_bytes(plistlib.dumps(data))
    launch("write-failure")
    assert records()[key] == data["records"][key] and not Pages.requests

    # A damaged record cannot trigger even a partial automatic load.
    for bad in (dict(legacy, selected=-1), dict(legacy, tabs=[origin, "file:///start.html", origin]),
                dict(saved, windows=[front, dict(back, tabs=["http://user:secret@127.0.0.1/"])]),
                dict(saved, windows=[front, dict(back, selected=1)]),
                dict(saved, windows=[front, dict(back, tabs=[origin] * 126)]),
                dict(saved, clean="yes")):
        data["records"][key] = bad
        profile.write_bytes(plistlib.dumps(data))
        launch("fresh")
        assert not Pages.requests


with tempfile.TemporaryDirectory() as root, ThreadingHTTPServer(("127.0.0.1", 0), Pages) as server:
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    try:
        server.home = Path(root)
        exercise(server.home, f"http://127.0.0.1:{server.server_port}")
    finally:
        Pages.release.set()
        server.shutdown()
        thread.join()
