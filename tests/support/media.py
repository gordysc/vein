"""Serve only the synthetic sample document on an ephemeral loopback port."""

import base64
import io
import os
import subprocess
import sys
import threading
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def encoded(data):
    return base64.b64encode(data).decode("ascii")


pcm = io.BytesIO()
with wave.open(pcm, "wb") as stream:
    stream.setparams((1, 2, 8000, 0, "NONE", ""))
    stream.writeframes(bytes(8000 * 2 * 8))

page = f"""<!doctype html><title>Media test</title>
<button style="position:absolute;inset:0 auto auto 0;width:150px;height:48px"
        onclick="action()">Activate</button>
<audio id="sound" loop src="data:audio/wav;base64,{encoded(pcm.getvalue())}"></audio>
<video id="movie" src="data:video/mp4;base64,{encoded(Path(sys.argv[1]).read_bytes())}"></video>
<audio id="silent" muted></audio>
<audio id="bad" src="data:audio/x-vein,invalid"></audio>
<script>
let action = () => sound.play(), denied = false, blocked = false;
document.documentElement.requestFullscreen().catch(() => denied = true);
sound.play().catch(() => blocked = true);
</script>""".encode()


class Sample(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    def log_message(self, *args):
        pass


with ThreadingHTTPServer(("127.0.0.1", 0), Sample) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    os.environ["VEIN_MEDIA_URL"] = f"http://127.0.0.1:{server.server_port}/"
    sys.exit(subprocess.call(sys.argv[2:]))
