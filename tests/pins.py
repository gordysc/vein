"""Exercise pinning across real restarts in one disposable profile."""

import os
import plistlib
import socket
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Pages(BaseHTTPRequestHandler):
    requests = []
    release = threading.Event()

    def do_GET(self):
        self.requests.append(self.path)
        if self.path == "/pending":
            self.release.wait(15)
            return
        if self.path == "/last":
            self.release.set()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(f"<!doctype html><title>{self.path}</title>".encode())


with tempfile.TemporaryDirectory() as home, serve(Pages) as origin:
    profile = Path(home) / "Library/Application Support/Vein/profile.plist"
    key = "session.snapshot"

    def launch(phase):
        Pages.requests.clear()
        print("Pinned tabs", phase, flush=True)
        subprocess.run(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Pins.m"],
                       env=dict(os.environ, VEIN_TEST_HOME=home, PIN_PHASE=phase, PIN_URL=origin),
                       check=True)
        return plistlib.loads(profile.read_bytes())["records"].get(key)

    saved = launch("seed")
    assert Pages.requests.count("/moving") == Pages.requests.count("/first") == 1
    assert saved["clean"] and saved["version"] == 2 and len(saved["windows"]) == 2
    windows = sorted(saved["windows"], key=lambda window: len(window["tabs"]))
    assert windows == [
        dict(tabs=[origin + "first", origin + "regular"], selected=0, pinned=[0]),
        dict(tabs=[origin + "other", origin + "moving", origin + "last"], selected=1, pinned=[0, 1]),
    ]
    for phase in ("interrupt", "restore"):
        dirty = launch(phase)
        assert not dirty["clean"] and sorted(dirty["windows"], key=lambda w: len(w["tabs"])) == windows
        assert sorted(Pages.requests) == ["/first", "/moving"]
    assert launch("discard") is None and not Pages.requests

    def seed(snapshot, restore=True):
        data = plistlib.loads(profile.read_bytes())
        data["records"][key] = snapshot
        data["records"]["session.restoreOnStartup"] = restore
        profile.write_bytes(plistlib.dumps(data))

    seed(saved)
    assert launch("clear") is None
    assert launch("fresh") is None and not Pages.requests
    seed(saved, restore=False)
    assert launch("fresh") is None and not Pages.requests
    # A bound, non-listening loopback port refuses the first load.
    with socket.socket() as refused:
        refused.bind(("127.0.0.1", 0))
        url = f"http://127.0.0.1:{refused.getsockname()[1]}/offline"
        seed(dict(saved, windows=[dict(tabs=[url], selected=0, pinned=[0])]))
        launch("offline")
    # Never partially load a snapshot with invalid layout metadata.
    seed(dict(saved, windows=[windows[0], dict(windows[1], pinned=[0, True])]))
    assert launch("fresh") is None and not Pages.requests
