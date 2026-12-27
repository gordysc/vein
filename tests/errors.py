import io
import os
import tempfile
import wave
from pathlib import Path
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    visits = 0

    def log_message(self, *args):
        pass

    def do_POST(self):
        self.close_connection = True

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/stall":
            done.wait(30)
            return
        if path == "/drop" or (path == "/h2" and offline.exists()):
            self.close_connection = True
            return
        if path == "/silence.wav":
            data = io.BytesIO()
            with wave.open(data, "wb") as sound:
                sound.setparams((1, 1, 8000, 0, "NONE", ""))
                sound.writeframes(bytes([128]) * 8000)
            self.respond(200, "audio/wav", data.getvalue())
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
        if path.startswith("/h"):
            body = f"<!doctype html><title>{path}</title>".encode()
        if path == "/form":
            body = b'<!doctype html><title>Form</title><form method="post" action="/submit"><input name="a" value="1"></form>'
        self.respond(status, "text/html; charset=utf-8", body)

    def respond(self, status, mime, body):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


done = threading.Event()
with tempfile.TemporaryDirectory() as work, ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    offline = Path(work) / "offline"
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    try:
        url = f"http://127.0.0.1:{server.server_port}/"
        sys.exit(subprocess.call(["bash", "tests/support/run-app.sh", sys.argv[1], "tests/Errors.m"],
                                 env=dict(os.environ, VEIN_ERRORS_URL=url, VEIN_ERRORS_OFFLINE=str(offline))))
    finally:
        done.set()
        server.shutdown()
        thread.join()
