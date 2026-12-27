"""Serve only the synthetic sample document on an ephemeral loopback port."""

import base64
import io
import json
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

audio = f"data:audio/wav;base64,{encoded(pcm.getvalue())}"
player_page = f"""<!doctype html><button onclick="player.play()">Play frame</button>
<div id="host"></div>
<script>
const player = new Audio("{audio}");
player.loop = true;
host.attachShadow({{mode:"open"}}).append(player);
player.onvolumechange = () => parent.postMessage(player.muted ? "muted" : "unmuted", "*");
</script>"""
# document.open clears window listeners, including the original pagehide hook.
markup = json.dumps(player_page).replace("</", r"<\/")
frame = f"""<!doctype html><script>
window.onload = () => {{
    document.open();
    document.write({markup});
    document.close();
}};
</script>""".encode()

page = f"""<!doctype html><title>Media test</title>
<button style="position:absolute;inset:0 auto auto 0;width:150px;height:48px"
        onclick="action()">Activate</button>
<button style="position:absolute;left:0;top:50px;width:150px;height:48px"
        onclick="movie.requestFullscreen()">Full screen</button>
<iframe id="child" style="position:absolute;left:0;top:100px" src="FRAME_URL"></iframe>
<form name="exitFullscreen"><input name="querySelectorAll"><input name="shadowRoot"></form>
<audio id="sound" loop src="{audio}"></audio>
<video id="movie" src="data:video/mp4;base64,{encoded(Path(sys.argv[1]).read_bytes())}"></video>
<audio id="silent" muted></audio>
<audio id="bad" src="data:audio/x-vein,invalid"></audio>
<script>
let action = () => sound.play(), denied = false, blocked = false;
document.documentElement.requestFullscreen().catch(() => denied = true);
sound.play().catch(() => blocked = true);
let frameState, retry = true;
window.onmessage = e => frameState = e.data;
document.onfullscreenchange = () => {{
    if (document.fullscreenElement) history.replaceState(null, "", "#watch");
    else if (retry) {{
        retry = false;
        movie.requestFullscreen().catch(() => document.title = "Reentry denied");
    }}
}};
</script>""".encode()


class Sample(BaseHTTPRequestHandler):
    def do_GET(self):
        body = self.server.body
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


with ThreadingHTTPServer(("127.0.0.1", 0), Sample) as server, \
        ThreadingHTTPServer(("127.0.0.1", 0), Sample) as child:
    child.body = frame
    server.body = page.replace(b"FRAME_URL", f"http://127.0.0.1:{child.server_port}/".encode())
    threading.Thread(target=child.serve_forever, daemon=True).start()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    os.environ["VEIN_MEDIA_URL"] = f"http://127.0.0.1:{server.server_port}/"
    sys.exit(subprocess.call(sys.argv[2:]))
