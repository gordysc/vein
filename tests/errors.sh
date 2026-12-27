#!/bin/bash
set -eu

python3 - "$1" <<'PY'
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    visits = 0

    def log_message(self, *args):
        pass

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/stall":
            done.wait(30)
            return
        if path == "/drop":
            self.close_connection = True
            return
        status = 200
        title = "First page"
        if path == "/recover":
            Handler.visits += 1
            title = f"Recovered {Handler.visits}"
        if path == "/unavailable":
            status = 503
            title = "Server supplied this body"
        body = f"<!doctype html><body>{title}<script>document.title = document.body.innerText</script>".encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


done = threading.Event()
with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    try:
        url = f"http://127.0.0.1:{server.server_port}/"
        sys.exit(subprocess.call(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Errors.m"],
                                 env=dict(os.environ, VEIN_ERRORS_URL=url)))
    finally:
        done.set()
        server.shutdown()
        thread.join()
PY
