"""Check that each accepted external URL reaches the loopback fixture once."""

import os
import subprocess
import sys
from http.server import BaseHTTPRequestHandler

from fixtures.serve import serve

requests = []


class Links(BaseHTTPRequestHandler):
    def do_GET(self):
        requests.append(self.path)
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"<!doctype html><title>Link fixture</title>")


with serve(Links) as base:
    url = base.rstrip("/")
    subprocess.run(
        ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/LinksTest.m",
         "search terms", url + "/first", "file:///", url + "/bad%xx",
         url + "/space here", url + "/second?q=a%20b#part"],
        env=dict(os.environ, VEIN_LINKS_ORIGIN=url), check=True)

assert sorted(requests) == ["/first", "/fourth", "/second?q=a%20b", "/third"]
