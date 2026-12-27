"""Two disposable sites. Only serve the routes below, never a filesystem tree."""

import base64
import io
import sys
import wave
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from fixtures.serve import serve

REPORT = b"item,count\nnotebook,3\n"
SESSION = "desk=active"


def silence():
    data = io.BytesIO()
    with wave.open(data, "wb") as audio:
        audio.setparams((1, 1, 8000, 0, "NONE", ""))
        audio.writeframes(b"\x80" * 2000)
    return base64.b64encode(data.getvalue()).decode("ascii")


class Site(BaseHTTPRequestHandler):
    def handle(self):
        try:
            super().handle()
        except (ConnectionResetError, BrokenPipeError):
            # Closing a tab can reset a speculative connection before a request.
            pass

    def submitted(self, expected):
        return (self.headers.get("Content-Length") == str(len(expected))
                and self.rfile.read(len(expected)) == expected)

    def reply(self, body=b"", status=200, kind="text/html; charset=utf-8", **headers):
        if isinstance(body, str):
            body = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.end_headers()
        self.wfile.write(body)


@contextmanager
def sites():
    # State belongs to this pair of servers only. Ports isolate localStorage,
    # not cookies. Scope the synthetic session cookie to the desk path.
    approved = False
    signed_in = False

    class Identity(Site):
        def do_GET(self):
            if self.path != "/":
                return self.reply(status=404)
            self.reply("""<!doctype html><title>Identity</title>
                <form method=post><label>Demo name <input name=user required></label>
                <button>Approve</button></form>
                <script>
                if (localStorage.getItem('site') === null) {
                  localStorage.setItem('site', 'identity');
                }
                </script>""")

        def do_POST(self):
            nonlocal approved
            if self.path != "/" or not self.submitted(b"user=demo"):
                return self.reply(status=403)
            approved = True
            self.reply(f"""<!doctype html><title>Approved</title>
                <script>
                opener.postMessage('approved', '{app[:-1]}');
                window.close();
                </script>""")

    class Desk(Site):
        def authorized(self):
            return signed_in and SESSION in self.headers.get("Cookie", "").split("; ")

        def do_GET(self):
            if self.path == "/":
                self.reply(status=302, Location="/signin")
            elif self.path == "/signin":
                self.reply((HERE / "signin.html").read_text().replace("IDENTITY", identity[:-1]))
            elif self.path == "/desk/" and self.authorized():
                self.reply((HERE / "desk.html").read_text().replace("SILENCE", silence()))
            elif self.path == "/desk/items" and self.authorized():
                self.reply('{"item":"notebook","count":3}', kind="application/json")
            elif self.path == "/desk/report" and self.authorized():
                self.reply(REPORT, kind="text/csv",
                           Content_Disposition='attachment; filename="vein-report.csv"')
            elif self.path == "/signed-out":
                self.reply("<!doctype html><title>Signed out</title><h1>Signed out</h1>")
            elif self.path.startswith("/desk/"):
                cookies = self.headers.get("Cookie", "").split("; ")
                present = any(cookie.startswith("desk=") for cookie in cookies)
                self.reply(status=403, X_Desk_Cookie="present" if present else "absent")
            else:
                self.reply(status=404)

        def do_POST(self):
            nonlocal approved, signed_in
            if self.path == "/session" and approved and self.submitted(b"result=approved"):
                approved = False
                signed_in = True
                self.reply(status=303, Location="/desk/",
                           Set_Cookie=SESSION + "; Path=/desk/; HttpOnly; SameSite=Lax")
            elif self.path == "/desk/logout" and self.authorized():
                signed_in = False
                self.reply(status=303, Location="/signed-out",
                           Set_Cookie="desk=; Path=/desk/; Max-Age=0")
            else:
                self.reply(status=403)

    with serve(Desk) as app, serve(Identity) as identity:
        yield app, identity


if __name__ == "__main__":
    from threading import Event

    with sites() as (desk, _):
        print(f"Open {desk} in a disposable profile. Press Ctrl-C here to stop.", flush=True)
        try:
            Event().wait()
        except KeyboardInterrupt:
            pass
