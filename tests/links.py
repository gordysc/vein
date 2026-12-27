"""Check that each accepted external URL reaches the loopback fixture once."""

import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

requests = []


class Links(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        requests.append(self.path)
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"<!doctype html><title>Link fixture</title>")


with ThreadingHTTPServer(("127.0.0.1", 0), Links) as server:
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    try:
        url = f"http://127.0.0.1:{server.server_port}"
        subprocess.run(
            ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/LinksTest.m",
             "search terms", url + "/first", "file:///", url + "/bad%xx",
             url + "/space here", url + "/second?q=a%20b#part"],
            env=dict(os.environ, VEIN_LINKS_ORIGIN=url), check=True)
    finally:
        server.shutdown()
        thread.join()

assert sorted(requests) == ["/first", "/fourth", "/second?q=a%20b", "/third"]
