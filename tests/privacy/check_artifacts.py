"""Check disposable test artifacts without printing data, paths or markers."""

import argparse
import plistlib
import re
import stat
import subprocess
import uuid
from io import BytesIO
from itertools import chain
from pathlib import Path


def contains_marker(stream, patterns):
    overlap = max(map(len, patterns)) - 1
    tail = b""
    while chunk := stream.read(65536):
        data = tail + chunk.lower()
        if any(pattern in data for pattern in patterns):
            return True
        tail = data[-overlap:]
    return False


def check(path, patterns):
    mode = path.lstat().st_mode
    if any(pattern in path.name.encode().lower() for pattern in patterns):
        raise SystemExit("Synthetic browsing data found in an artifact name.")
    if stat.S_ISDIR(mode):
        return sum(check(child, patterns) for child in path.iterdir())
    if not stat.S_ISREG(mode):
        raise SystemExit("Cannot check links or special files.")
    with path.open("rb") as stream:
        if contains_marker(stream, patterns):
            raise SystemExit("Synthetic browsing data found in an artifact.")
    return 1


def check_artifacts(markers, artifacts, *outputs, optional_dirs=()):
    if not markers or not all(marker.isascii() and len(marker) >= 8 for marker in markers):
        raise SystemExit("Use distinct ASCII markers of at least eight characters.")
    patterns = [marker.lower().encode(encoding) for marker in markers
                for encoding in ("utf-8", "utf-16-le", "utf-16-be")]
    for output in outputs:
        if contains_marker(BytesIO(output), patterns):
            raise SystemExit("Synthetic browsing data found in process output.")
    try:
        for artifact in artifacts:
            if not check(artifact, patterns):
                raise SystemExit("No files to check in a requested directory.")
        for directory in optional_dirs:
            try:
                directory.lstat()
            except FileNotFoundError:
                continue
            check(directory, patterns)
    except (OSError, UnicodeError):
        raise SystemExit("Could not read all requested artifacts.") from None


def app_dirs(home):
    # Match the disposable domain in tests/support/run-app.sh. Never enumerate
    # the shared roots or inspect another test's (or a user's) data.
    identity = uuid.uuid5(uuid.NAMESPACE_URL, str(home.resolve()))
    domain = f"org.gordysc.vein.test.{identity}"
    for key in ("DARWIN_USER_CACHE_DIR", "DARWIN_USER_TEMP_DIR"):
        root = subprocess.check_output(["/usr/bin/getconf", key], text=True).strip()
        if not Path(root).is_absolute():
            raise SystemExit("Cannot locate test cache or temporary directory.")
        yield Path(root) / domain
        for helper in ("Networking", "GPU", "WebContent", "WebContent.CaptivePortal",
                       "WebContent.Development", "WebContent.EnhancedSecurity"):
            yield Path(root) / f"com.apple.WebKit.{helper}+{domain}"


def check_recovery(directory, *, cleared):
    """Require real profile records in both copies before testing deletion."""
    try:
        primary = (directory / "profile.plist").read_bytes()
        backup = (directory / "recovery.plist").read_bytes()
        records = plistlib.loads(primary)["records"]
    except (OSError, plistlib.InvalidFileException, ValueError, TypeError, KeyError):
        raise SystemExit("Cannot verify the profile recovery copy.") from None
    if primary != backup:
        raise SystemExit("Profile and recovery copy differ.")
    if not isinstance(records, dict) or not records.get("bookmarks.items.v1"):
        raise SystemExit("Missing retained bookmark.")
    keys = ("history.visits", "session.snapshot")
    if cleared:
        if any(key in records for key in keys):
            raise SystemExit("Cleared records remain in the profile.")
    elif not all(records.get(key) for key in keys):
        raise SystemExit("Missing pre-clear records.")
    return records


def check_private_records(records, origin, *, clean):
    """Check the complete expected layout, including unloaded destinations."""
    regular = origin + "VeinRegular85"
    window = {"selected": 0, "tabs": [regular]}
    if clean:
        window["pinned"] = [0]
    snapshot = records.get("session.snapshot")
    if (snapshot != {"version": 2, "clean": clean, "windows": [window]}
            or snapshot["clean"] is not clean):
        raise SystemExit("Unexpected regular session after private browsing.")

    visits = records.get("history.visits")
    if (not isinstance(visits, list) or not visits or (not clean and len(visits) != 1)
            or any(not isinstance(item, dict) or item.get("url") != regular for item in visits)):
        raise SystemExit("Unexpected history after private browsing.")
    rows = records.get("bookmarks.items.v1")
    if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
        raise SystemExit("Unexpected saved bookmark count.")
    identity = rows[0].get("id")
    expected = {"title": "VeinExport85", "url": origin + "VeinExport85", "parent": "", "id": identity}
    if not isinstance(identity, str) or not identity or rows[0] != expected:
        raise SystemExit("Unexpected saved bookmark after private browsing.")
    return identity


def check_export(path, origin):
    # Compare the entire one-bookmark fixture. Extra attributes, comments
    # and unmarked profile metadata must fail too.
    expected = f"""<!DOCTYPE NETSCAPE-Bookmark-file-1>
<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
<TITLE>Bookmarks</TITLE>
<H1>Bookmarks</H1>
<DL><p>
<DT><A HREF="{origin}VeinExport85">VeinExport85</A>
</DL><p>
"""
    try:
        if not stat.S_ISREG(path.lstat().st_mode) or path.read_bytes() != expected.encode():
            raise SystemExit("Unexpected bookmark export contents.")
    except OSError:
        raise SystemExit("Cannot read the bookmark export.") from None


def check_launch(result, home, markers, phase, *, clearing=False, interrupted=False, output_only=()):
    check_artifacts([*markers, *output_only], [], result.stdout, result.stderr)
    failed = result.returncode != 0
    if interrupted:
        failed = not (failed and result.stderr.splitlines()[-1:] == [b"Vein test failed (exit -9)"])
    # An aborted clear may still have its initial records. Private data must
    # stay off disk even if the test stops before its intended interruption.
    if not failed:
        check_artifacts(markers, [home], optional_dirs=app_dirs(home))
        return
    if not clearing:
        # Compilation or startup can fail before any files are created.
        check_artifacts(markers, [], optional_dirs=chain([home], app_dirs(home)))
    # Never echo raw logs. Retain only known, path-free harness diagnostics.
    detail = re.search(rb"^(?:Private (?:assertion |timeout on line )\d+|"
                       rb"Clear data (?:assertion failed|timed out) on line \d+|"
                       rb"Residual category (?:Cookies and site storage|Cached images and files|"
                       rb"Site permissions|Browsing history|Session recovery)|"
                       rb"Vein test failed \(exit -?\d+\)|No Vein window after launch|"
                       rb"Test preferences domain already exists|Vein test timed out)$",
                       result.stderr, re.MULTILINE)
    reason = detail[0].decode("ascii") if detail else f"launcher exit {result.returncode}"
    raise SystemExit(f"{phase} failed ({reason})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--marker", action="append", required=True)
    parser.add_argument("artifacts", type=Path, nargs="+")
    args = parser.parse_args()
    check_artifacts(args.marker, args.artifacts)
