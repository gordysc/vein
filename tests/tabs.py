"""Hold two committed pages open until the tab test releases their responses."""

import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

release = threading.Event()


class Pages(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/release":
            release.set()
        page = {"/first": "First", "/second": "Second", "/third": "Third",
                "/left": "Left", "/right": "Right"}.get(self.path, "Done")
        body = f"""<!doctype html><title>{page}</title>
            <body style="margin:0;height:4000px">
            <a href="/second" style="display:block;height:100px">Next</a>
            <input id="entry">""".encode()
        # Flush enough HTML for WebKit to parse the title before EOF.
        body += b" " * 16384
        tail = b"</body>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body) + len(tail)))
        self.end_headers()
        try:
            self.wfile.write(body)
            if self.path in ("/left", "/right"):
                release.wait(30)
            self.wfile.write(tail)
        except (BrokenPipeError, ConnectionResetError):
            pass  # A tab may close while the response is still in flight.


with ThreadingHTTPServer(("127.0.0.1", 0), Pages) as server:
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    try:
        url = f"http://127.0.0.1:{server.server_port}"
        sys.exit(subprocess.call(["/bin/bash", "tests/support/run-app.sh", sys.argv[1], sys.argv[2]],
                                 env=dict(os.environ, VEIN_TABS_URL=url)))
    finally:
        release.set()
        server.shutdown()
        thread.join()
