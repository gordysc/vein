"""Two ephemeral loopback origins for the opener and the sign-in popup."""

import os
import subprocess
import sys
import threading
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        body = f"""<!doctype html><title>Ready</title>
            <style>body {{ margin:0 }} body > * {{ display:block; height:50px; width:300px;
                box-sizing:border-box; }}</style>
            <a target="_blank" rel="noopener" href="/child">Link</a>
            <button onclick="popup = window.open('{identity}', '_blank')">Sign in</button>
            <a href="mailto:test@example.invalid">Mail</a>
            <button onclick="alert('First'); alert('Second'); document.title='Done'">Dialogs</button>
            <form><input style="width:100%; height:100%"></form>
            <a href="/next">Leave</a>
            <button onclick="document.title=confirm('Continue?')?'Yes':'No'">Confirm</button>
            <button onclick="document.title=prompt('Name','Sample')||'None'">Prompt</button>
            <a href="vein-unsupported:example">Unsupported</a>
            <script>
            if (location.pathname === '/start') {{
              document.title = window.open('/blocked') === null ? 'Blocked' : 'Unexpected';
              onmessage = e => {{
                if (e.source === popup && e.origin === '{identity}' && e.data === 'ok')
                  document.title = 'Signed in';
              }};
            }}
            if (location.origin === '{identity}') {{
              opener.postMessage('ok', '{site}');
              window.close();
            }}
            </script>""".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


@contextmanager
def origin():
    with ThreadingHTTPServer(("127.0.0.1", 0), Page) as server:
        thread = threading.Thread(target=server.serve_forever, args=(0.05,))
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()
            thread.join()


with origin() as site, origin() as identity:
    sys.exit(subprocess.call(sys.argv[1:], env=dict(os.environ, VEIN_CONTEXT_URL=site)))
