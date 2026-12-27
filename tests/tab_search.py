"""Count every request and check that tab queries stay out of app data."""

import os
import subprocess
import sys
import tempfile
from collections import Counter
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve
from privacy.check_artifacts import app_dirs, check_artifacts


class Pages(BaseHTTPRequestHandler):
    requests = Counter()

    def do_GET(self):
        self.requests[self.path] += 1
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(b"<!doctype html><title>Shared heading</title><input>")


with tempfile.TemporaryDirectory() as directory, serve(Pages) as url:
    home = Path(directory)
    subprocess.run(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/TabSearchTest.m"],
                   env=dict(os.environ, VEIN_TEST_HOME=directory, VEIN_FIXTURE_URL=url,
                            VEIN_TEST_TIMEOUT="75"), check=True)
    expected = [f"/page-{n}" for n in range(30)] + ["/private-a", "/private-b", "/private-c", "/changed"]
    if Pages.requests != Counter(expected):
        sys.exit("Unexpected tab search request count")
    check_artifacts(["tab-query-79", "private-query-79"], [home], optional_dirs=app_dirs(home))
