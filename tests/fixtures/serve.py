"""Run one command with a disposable HTTP fixture at VEIN_FIXTURE_URL."""

import os
import subprocess
import sys
import threading
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAGE = b"<!doctype html><title>Vein fixture</title><h1>Local page</h1>"


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(PAGE)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(PAGE)


@contextmanager
def serve(handler=Fixture):
    """Serve a fixture for this scope only, including when an assertion fails."""
    class QuietHandler(handler):
        def log_message(self, *args):
            # Request paths can contain browsing data.
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), QuietHandler) as server:
        url = f"http://127.0.0.1:{server.server_port}/"
        thread = threading.Thread(target=server.serve_forever, args=(0.05,))
        thread.start()
        try:
            yield url
        finally:
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    if not sys.argv[1:]:
        sys.exit("usage: serve.py COMMAND [ARGS...]")
    with serve() as url:
        sys.exit(subprocess.call(sys.argv[1:], env=dict(os.environ, VEIN_FIXTURE_URL=url)))
