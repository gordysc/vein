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

    def log_message(self, *args):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.do_GET()

    def do_GET(self):
        self.requests.append((self.command, self.path))
        body = f"<!doctype html><title>{self.path}</title>"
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
        subprocess.run(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/SessionTest.m"],
                       env=dict(os.environ, VEIN_TEST_HOME=str(home), SESSION_PHASE=phase,
                                SESSION_URL=origin), check=True)

    profile = home / "Library/Application Support/Vein/profile.plist"
    key = "session.snapshot"

    def records():
        return plistlib.loads(profile.read_bytes())["records"]

    launch("seed")
    saved = records()[key]
    assert saved == {"version": 1, "clean": True, "selected": 2,
                     "tabs": [origin + path for path in ("/three", "/one", "/two")]}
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

    # A damaged record cannot trigger even a partial automatic load.
    Pages.requests.clear()
    data = plistlib.loads(profile.read_bytes())
    data["records"]["session.restoreOnStartup"] = True
    for bad in (dict(saved, selected=-1), dict(saved, tabs=[origin, "file:///start.html", origin]),
                dict(saved, tabs=[origin, origin, "http://user:secret@127.0.0.1/"]),
                dict(saved, clean="yes")):
        data["records"][key] = bad
        profile.write_bytes(plistlib.dumps(data))
        launch("fresh")
        assert not Pages.requests


with tempfile.TemporaryDirectory() as root, ThreadingHTTPServer(("127.0.0.1", 0), Pages) as server:
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    try:
        exercise(Path(root), f"http://127.0.0.1:{server.server_port}")
    finally:
        server.shutdown()
        thread.join()
