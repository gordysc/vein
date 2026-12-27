"""Loopback-only interrupted, held and complete WebKit downloads."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler

from fixtures.serve import serve

PAGE = b"""<!doctype html><title>Files</title>
<a href=/duplicate style="display:block;height:70px">Download</a>
<input type=file id=single><input type=file id=many multiple>
<a href=/slow download=slow.bin id=slow>Save</a>"""
DATA = bytes(range(256)) * 1024


class Transfers(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/changed":
            # The URL was a web page when it was first recorded in History.
            self.path = "/duplicate" if getattr(self.server, "visited", False) else "/"
            self.server.visited = True
        if self.path not in ("/", "/retry", "/slow", "/finish", "/fail", "/duplicate", "/new"):
            self.send_error(404)
            return
        retry = self.path == "/fail" and (folder / "release").exists()
        if retry:
            while not (folder / "headers").exists():
                if finished.wait(0.02):
                    return
        page = self.path == "/"
        body = PAGE if page else DATA
        self.send_response(200)
        self.send_header("Content-Type", "text/html" if page else "application/octet-stream")
        if self.path == "/new":
            self.send_header("Content-Disposition", 'attachment; filename="new.bin"')
        if self.path in ("/retry", "/duplicate"):
            self.send_header("Content-Disposition", 'attachment; filename="report.bin"')
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.path == "/retry" and not interrupted.is_set():
            interrupted.set()
            self.wfile.write(body[:65536])
        elif self.path in ("/finish", "/fail") and not retry:
            self.wfile.write(body[:65536])
            while not finished.wait(0.02):
                if (folder / "release").exists():
                    if self.path == "/finish":
                        self.wfile.write(body[65536:])
                    break
        elif self.path == "/slow" or retry:
            self.wfile.write(body[:65536])
            finished.wait(30)
        else:
            self.wfile.write(body)


interrupted = threading.Event()
finished = threading.Event()
with tempfile.TemporaryDirectory() as tmp, serve(Transfers) as url, serve(Transfers) as private:
    folder = Path(tmp) / "test-files"
    try:
        env = dict(os.environ, VEIN_TRANSFER_URL=url, VEIN_TRANSFER_TMP=tmp, VEIN_PRIVATE_URL=private)
        result = subprocess.call(sys.argv[1:], env=env)
        if result:
            sys.exit(result)
        partials = ("quit.bin", "private.bin", "close.bin", "fail.bin")
        if any(folder.rglob(".vein-*")) or any((folder / name).exists() for name in partials):
            sys.exit("Quit left a partial download")
        if (folder / "release").exists() and (folder / "finish.bin").read_bytes() != DATA:
            sys.exit("Close disturbed a completed download")
    finally:
        finished.set()
