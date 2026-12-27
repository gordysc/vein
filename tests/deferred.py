"""Count actual requests through clean, interrupted and cleared restores."""

import json
import os
import plistlib
import subprocess
import sys
import tempfile
import threading
import uuid
from collections import Counter
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Pages(BaseHTTPRequestHandler):
    requests = []
    release = threading.Event()

    def do_GET(self):
        self.requests.append(self.path)
        body = b"<!doctype html><title>Ready</title><button onclick=\"fetch('/release')\">Go</button>"
        if self.path == "/14" and not self.release.is_set():
            body += b'<img src="/hold">'
        if self.path == "/hold":
            self.release.wait(30)
        if self.path == "/release":
            self.release.set()
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(body)


def exercise(home, origin):
    profile = home / "Library/Application Support/Vein/profile.plist"
    profile.parent.mkdir(parents=True)
    visits = Counter()

    def window(numbers, selected):
        return {"selected": selected, "tabs": [
            origin + ("results?q=deferred%20sample" if i == 0 else str(i)) for i in numbers
        ]}

    def seed(windows):
        visits.clear()
        records = {"session.restoreOnStartup": True,
                   "session.snapshot": {"version": 2, "clean": True, "windows": windows}}
        profile.write_bytes(plistlib.dumps({"version": 2, "store": str(uuid.uuid4()), "records": records}))

    def launch(phase, windows, extra=()):
        print("Deferred restore", phase, flush=True)
        Pages.requests.clear()
        subprocess.run(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Deferred.m"],
                       env=dict(os.environ, VEIN_TEST_HOME=str(home), VEIN_TEST_TIMEOUT="60",
                                DEFERRED_PHASE=phase, DEFERRED_WINDOWS=json.dumps(windows),
                                VEIN_FIXTURE_URL=origin), check=True)
        expected = [w["tabs"][w["selected"]] for w in windows] + [origin + path for path in extra]
        requests = Counter("/" + url[len(origin):] for url in expected)
        if phase == "clean":
            requests.update(["/hold", "/release"])
        assert Counter(Pages.requests) == requests, "unexpected request or duplicate load"
        records = plistlib.loads(profile.read_bytes())["records"]
        visits.update(expected)
        assert Counter(v["url"] for v in records["history.visits"]) == visits
        return records.get("session.snapshot")

    windows = [window(range(10), 4), window(range(10, 20), 4), window(range(20, 30), 0)]
    seed(windows)
    assert launch("clean", windows) == {"version": 2, "clean": False, "windows": windows}
    saved = launch("recover", windows, ["results?q=deferred%20sample", "replacement", "9"])
    changed = [window([*range(10, 20), 9], 10), window([8, 0, "replacement", *range(3, 8)], 1), windows[2]]
    assert saved == {"version": 2, "clean": True, "windows": changed}
    assert launch("clear", changed, ["19", "10", "12"]) is None
    assert launch("fresh", []) is None

    limit = [window(range(1, 129), 127)]
    seed(limit)
    assert launch("limit", limit) == {"version": 2, "clean": True, "windows": limit}


with tempfile.TemporaryDirectory() as root, serve(Pages) as url:
    try:
        exercise(Path(root), url)
    finally:
        Pages.release.set()
