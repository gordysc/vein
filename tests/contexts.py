"""Two ephemeral loopback origins for the opener and the sign-in popup."""

import os
import subprocess
import sys
from http.server import BaseHTTPRequestHandler

from fixtures.serve import serve


class Page(BaseHTTPRequestHandler):
    def redirect(self, url):
        self.send_response(302)
        self.send_header("Location", url)
        self.end_headers()

    def do_POST(self):
        if self.path == "/save":
            return self.redirect("/saved")
        self.send_error(404)

    def do_GET(self):
        if self.path == "/image":
            self.connection.settimeout(20)
            try:
                self.connection.recv(1)
            except (ConnectionResetError, TimeoutError):
                pass
            return
        # Keep the site offline during Back, including on WebKit versions
        # that refetch the retained page to restore the history cursor.
        if self.path in ("/history", "/page11"):
            if self.path in visited:
                self.close_connection = True
                return
            visited.add(self.path)
        if self.path == "/redirect":
            return self.redirect("/next")
        if self.path == "/external":
            return self.redirect("tel:123")
        if self.path == "/empty":
            self.send_response(204)
            self.end_headers()
            return
        body = f"""<!doctype html><title>Ready</title>
            <style>body {{ margin:0 }} body > * {{ display:block; height:50px; width:300px;
                box-sizing:border-box; }}</style>
            <a target="_blank" rel="noopener" href="/child">Link</a>
            <button onclick="popup = window.open('{identity}'+(window.hold?'/hold':''), '_blank')">Sign in</button>
            <a href="mailto:test@example.invalid">Mail</a>
            <button onclick="alert('First'); alert('Second'); document.title='Done'">Dialogs</button>
            <form method="post" action="/save"><input name="target" style="width:100%; height:100%"></form>
            <a id="leave" href="/next">Leave</a>
            <button onclick="document.title=confirm('Continue?')?'Yes':'No'">Confirm</button>
            <button onclick="document.title=prompt('Name','Sample')||'None'">Prompt</button>
            <a href="vein-unsupported:example">Unsupported</a>
            <a href="{identity}/external">External redirect</a>
            <form method="post" action="#"><button style="height:100%">Search</button></form>
            <script>
            if (location.pathname === '/start') {{
              document.title = window.open('/blocked') === null ? 'Blocked' : 'Unexpected';
              document.querySelector('a').click();
              const frame = document.createElement('iframe');
              frame.style.display = 'none';
              frame.src = '{identity}/external';
              document.body.append(frame);
              onmessage = e => {{
                if (e.source === popup && e.origin === '{identity}' && e.data === 'ok')
                  document.title = 'Signed in';
              }};
            }}
            if (location.origin === '{identity}') {{
              opener.postMessage('ok', '{site}');
              if (location.pathname !== '/hold') window.close();
            }}
            </script>""".encode()
        if self.path == "/busy":
            body += b'<img src="/image">'
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


visited = set()
with serve(Page) as first, serve(Page) as second:
    site, identity = first.rstrip("/"), second.rstrip("/")
    sys.exit(subprocess.call(sys.argv[1:], env=dict(os.environ, VEIN_CONTEXT_URL=site)))
