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

from fixtures import profile_v1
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


def migrate(root, port, launch, v1_executable):
    home = root / "upgrade"
    directory = profile_v1.install(home, f"http://127.0.0.1:{port}/")
    file = directory / "profile.plist"
    recovery = directory / "recovery.plist"
    backup = shutil.copytree(directory, root / "before-upgrade")
    original = file.read_bytes()
    v1 = plistlib.loads(original)
    v2 = dict(v1, version=2)

    # Leave the interrupted session pending across both launches. Compare
    # every record, including order, dates, unknown values and nested versions.
    for _ in range(2):
        launch(home, "pending", PROFILE_STORE=v1["store"])
        assert plistlib.loads(file.read_bytes()) == v2
        assert recovery.read_bytes() == file.read_bytes()

    # Roll back the whole folder from the untouched offline copy.
    directory.rename(root / "after-upgrade")
    shutil.copytree(backup, directory)
    assert file.read_bytes() == recovery.read_bytes() == original
    if v1_executable:
        launch(home, "pending", executable=v1_executable, PROFILE_STORE=v1["store"])
        assert file.read_bytes() == recovery.read_bytes() == original

    launch(home, "unavailable", PROFILE_FAULT="full")
    assert file.read_bytes() == recovery.read_bytes() == original
    launch(home, "interrupt", PROFILE_FAULT="interrupt")
    assert plistlib.loads(file.read_bytes()) == v2
    assert recovery.read_bytes() == original
    launch(home, "pending", PROFILE_STORE=v1["store"])
    assert plistlib.loads(file.read_bytes()) == v2

    # Recover twice from the V1 mirror. A damaged primary must never be
    # implicitly replaced, even if its companion looks usable.
    for _ in range(2):
        recovery.write_bytes(original)
        file.write_bytes(original[:12])
        launch(home, "unavailable")
        assert file.read_bytes() == original[:12] and recovery.read_bytes() == original
        file.replace(root / "damaged")
        shutil.copyfile(recovery, file)
        launch(home, "pending", PROFILE_STORE=v1["store"])
        assert plistlib.loads(file.read_bytes()) == v2
        assert recovery.read_bytes() == file.read_bytes()


def exercise(root, port, current, v1_executable=None):
    a, b = root / "a", root / "b"
    a.mkdir()
    b.mkdir()

    def launch(home, phase, executable=current, **options):
        result = subprocess.run(
            ["bash", "tests/support/run-app.sh", executable, "tests/ProfileTest.m"],
            env=dict(os.environ, VEIN_TEST_HOME=str(home), PROFILE_PHASE=phase,
                     PROFILE_PORT=str(port), **options), capture_output=True)
        output = result.stdout + result.stderr
        # Only static labels may leave the captured app output.
        steps = re.findall(rb"^Profile step (startup|records|first|second|session|unrelated|clearing|logout|closing)$",
                           output, re.MULTILINE)
        step = steps[-1].decode() if steps else "launch"
        failure = f"Profile failure {phase} {step}"
        if any(secret in output for secret in (b"session=fixture", b"profile-sentinel", b"example.test",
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

    migrate(root, port, launch, v1_executable)
    # When the old build is available, also migrate a live loopback login.
    launch(a, "signin", executable=v1_executable or current)
    launch(b, "signin")
    file = a / "Library/Application Support/Vein/profile.plist"
    recovery = file.with_name("recovery.plist")
    original = file.read_bytes()
    metadata = plistlib.loads(original)
    fresh = plistlib.loads((b / file.relative_to(a)).read_bytes())
    assert metadata["version"] == (1 if v1_executable else 2)
    assert fresh["version"] == 2 and fresh["store"] != metadata["store"]

    with file.with_suffix(".lock").open() as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        launch(a, "unavailable")
        assert file.read_bytes() == recovery.read_bytes() == original
    for damaged in (plistlib.dumps(dict(metadata, version=99)), original[:12]):
        file.write_bytes(damaged)
        launch(a, "unavailable")
        assert file.read_bytes() == damaged and recovery.read_bytes() == original
    # Follow the recovery instructions from the temporary profile warning.
    file.rename(file.with_suffix(".damaged"))
    # A relaunch halfway through recovery must preserve the only good copy.
    launch(a, "unavailable")
    assert not file.exists() and recovery.read_bytes() == original
    shutil.copyfile(recovery, file)
    assert file.read_bytes() == original

    launch(a, "clear")
    assert plistlib.loads(file.read_bytes())["version"] == 2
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
    exercise(Path(tmp), urlsplit(url).port, *sys.argv[1:])
