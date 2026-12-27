"""Exercise profile launches with a real WebKit cookie and a loopback-only session."""

import fcntl
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler
from urllib.parse import urlsplit

from fixtures.serve import serve


class Session(BaseHTTPRequestHandler):
    def do_GET(self):
        signed_in = "session=fixture" in self.headers.get("Cookie", "")
        self.send_response(200)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "text/html")
        script = ""
        if self.path == "/signin":
            self.send_header("Set-Cookie", "session=fixture; Path=/; Max-Age=3600")
            script = "localStorage.setItem('account', 'fixture'); localStorage.setItem('other', 'keep');"
        elif self.path == "/signout":
            self.send_header("Set-Cookie", "session=; Path=/; Max-Age=0")
            script = "localStorage.removeItem('account');"
        self.end_headers()
        state = "member" if signed_in else "guest"
        self.wfile.write(f"""<!doctype html><script>
            {script}
            const account = localStorage.getItem('account');
            const cookie = document.cookie.includes('session=fixture');
            document.title = '{state}' + (cookie && account === 'fixture' ? '-saved' :
                !cookie && account === null ? '-empty' : '-partial');
        </script>""".encode())


def exercise(root, port):
    a, b = root / "a", root / "b"
    a.mkdir()
    b.mkdir()

    def launch(home, phase, **options):
        result = subprocess.run(
            ["bash", "tests/support/run-app.sh", sys.argv[1], "tests/ProfileTest.m"],
            env=dict(os.environ, VEIN_TEST_HOME=str(home), PROFILE_PHASE=phase,
                     PROFILE_PORT=str(port), **options), capture_output=True)
        output = result.stdout + result.stderr
        # Only static labels may leave the captured app output.
        steps = re.findall(rb"^Profile step (startup|records|first|second|session|unrelated|clearing|logout|closing)$",
                           output, re.MULTILINE)
        step = steps[-1].decode() if steps else "launch"
        failure = f"Profile failure {phase} {step}"
        if any(secret in output for secret in (b"session=fixture", b"profile-sentinel",
                                               b"/signin", b"/signout", str(home).encode())):
            sys.exit(f"{failure} redaction")
        if result.returncode:
            if phase == "empty":
                print("After clear" if home == a else "After signout", file=sys.stderr)
            if b"Test preferences domain already exists" in output:
                sys.exit(f"{failure} preferences")
            if b"Vein test timed out" in output:
                sys.exit(f"{failure} timeout")
            assertion = re.search(rb"Profile assertion ([0-9]+)", output)
            if assertion:
                sys.exit(f"{failure} assertion\nProfileTest.m line {int(assertion[1])}")
            sys.exit(f"{failure} runner")

    launch(a, "signin")
    launch(b, "signin")
    file = a / "Library/Application Support/Vein/profile.plist"
    recovery = file.with_name("recovery.plist")
    original = file.read_bytes()
    metadata = plistlib.loads(original)
    assert metadata["version"] == 1
    assert metadata["store"] != plistlib.loads((b / file.relative_to(a)).read_bytes())["store"]

    with file.with_suffix(".lock").open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        launch(a, "unavailable")
        assert file.read_bytes() == original
    for damaged in (plistlib.dumps(dict(metadata, version=99)), original[:12]):
        file.write_bytes(damaged)
        launch(a, "unavailable")
        assert file.read_bytes() == damaged
    # Follow the recovery instructions from the temporary profile warning.
    file.rename(file.with_suffix(".damaged"))
    # A relaunch halfway through recovery must preserve the only good copy.
    launch(a, "unavailable")
    assert not file.exists() and recovery.read_bytes() == original
    shutil.copyfile(recovery, file)
    assert file.read_bytes() == original

    launch(a, "clear")
    assert recovery.read_bytes() == file.read_bytes()
    assert b"profile-sentinel" not in recovery.read_bytes()
    launch(a, "empty")
    launch(b, "signout")
    launch(b, "empty", PROFILE_KEEP="1")
    # Quit with the page still open as well as closing its last window.
    launch(b, "signin")
    launch(b, "signout", PROFILE_QUIT="1")
    launch(b, "empty", PROFILE_KEEP="1")


with tempfile.TemporaryDirectory() as tmp, serve(Session) as url:
    exercise(Path(tmp), urlsplit(url).port)
