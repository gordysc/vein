"""One V1 upgrade, two restarts, a clear and a portable bookmark copy."""

import plistlib
import sys
import tempfile
import threading
from collections import Counter
from contextlib import contextmanager
from pathlib import Path

from sites import Site, serve

FORM = "/editor?item=pen&count=3"
PAGES = {
    "/city": "<title>City</title>",
    "/map": '<title>Map</title><a id="save" href="/slow">Download inventory</a>',
    FORM: '<title>Stock entry</title><form><label>Quantity <input></label></form>',
    "/review": "<title>Stock review</title>",
    "/private": "<title>Private stock</title>",
}
LAST_ROW = b"notebook,3\n"
PAYLOAD = LAST_ROW * 16384


@contextmanager
def inventory():
    # Count even the requests that never finish, including unintended restores.
    requests = Counter()
    release = threading.Event()
    lock = threading.Lock()

    class Inventory(Site):
        def do_GET(self):
            if self.path == "/favicon.ico":
                return self.reply(status=404)
            known = self.path in PAGES or self.path == "/slow"
            with lock:
                requests[self.path if known else "unexpected"] += 1
            if not known:
                return self.reply(status=404)
            if self.path != "/slow":
                return self.reply("<!doctype html>" + PAGES[self.path])
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="inventory.csv"')
            self.send_header("Content-Length", str(len(PAYLOAD)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(PAYLOAD[:-len(LAST_ROW)])
            if release.wait(30):
                self.wfile.write(LAST_ROW)

        def do_POST(self):
            if self.path == "/resume":
                release.set()
            elif self.path == "/select":
                # The clean launch must leave Review alone until its selection.
                with lock:
                    if requests["/review"]:
                        return self.reply(status=409)
            else:
                with lock:
                    requests["unexpected"] += 1
                return self.reply(status=404)
            self.reply(status=204)

    with serve(Inventory) as origin:
        try:
            yield origin, requests
        finally:
            release.set()


def bookmark_html(origin):
    return f"""<!DOCTYPE NETSCAPE-Bookmark-file-1>
<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
<TITLE>Bookmarks</TITLE>
<H1>Bookmarks</H1>
<DL><p>
  <DT><H3>Stock &amp; orders</H3>
  <DL><p>
    <DT><A HREF="{origin}review">Review</A>
    <DT><H3>Today</H3>
    <DL><p>
      <DT><A HREF="{origin}editor?item=pen&amp;count=3#entry">New quantity</A>
    </DL><p>
  </DL><p>
</DL><p>
"""


def check_bookmarks(rows, origin):
    # Compare against the intended edit, never against the exporter's output.
    # Generated IDs may differ between homes. Parent links and order must agree.
    expected = [
        ("Zürich", origin + "city", None),
        ("A map", origin + "map#north", None),
        ("Stock & orders", None, None),
        ("Review", origin + "review", 2),
        ("Today", None, 2),
        ("Réserve 東京", origin + "editor?item=pen&count=3#entry", 4),
    ]
    ids = [row["id"] for row in rows]
    if len(rows) != len(expected) or len(set(ids)) != len(ids) or not all(ids):
        sys.exit("FAILED: bookmark count or identity")
    for row, (title, url, parent) in zip(rows, expected):
        intended = (title, url, "" if parent is None else ids[parent])
        if (row["title"], row.get("url"), row["parent"]) != intended:
            sys.exit("FAILED: bookmark order, folder, title or destination")


def check_session(snapshot, origin, clean):
    # A wrong or private destination can hide in a deferred tab without
    # making any requests. Check both windows on disk as well as in Vein.
    front, back = snapshot["windows"]
    if (snapshot["clean"] is not clean or front["selected"] != (0 if clean else 1)
            or front.get("pinned") != [0] or back.get("pinned") or back["selected"] != 1
            or front["tabs"] != [origin + "editor?item=pen&count=3#draft", origin + "review"]
            or back["tabs"] != [origin + "city", origin + "map"]):
        sys.exit("FAILED: saved session order, selection, pins or exit state")


def exercise(launch):
    print("Journey: seed V1 and prepare bookmark HTML", flush=True)
    from fixtures import profile_v1

    with tempfile.TemporaryDirectory() as tmp, inventory() as (origin, requests):
        root = Path(tmp).resolve()
        home = root / "upgraded"
        directory = profile_v1.install(home, origin)
        profile = directory / "profile.plist"
        store = plistlib.loads(profile.read_bytes())["store"]
        (root / "import.html").write_text(bookmark_html(origin), encoding="utf-8")

        def phase(name, target, expected):
            print(f"Journey: {name} launch", flush=True)
            requests.clear()
            launch("upgrade", origin, VEIN_TEST_HOME=str(target), DAY_PHASE=name,
                   DAY_FILES=str(root))
            print(f"Journey: {name} requests and saved profile", flush=True)
            if requests != Counter(expected):
                sys.exit(f"FAILED: {name} unexpected or missing page requests")
            path = target / "Library/Application Support/Vein/profile.plist"
            data = plistlib.loads(path.read_bytes())
            if data["version"] != 2 or (data["store"] == store) != (target == home):
                sys.exit(f"FAILED: {name} profile version or store identity")
            records = data["records"]
            check_bookmarks(records["bookmarks.items.v1"], origin)
            if target == home and records["search.provider"] != "off":
                sys.exit(f"FAILED: {name} lost Search Off")
            if any(row["url"] == origin + "private" for row in records.get("history.visits", [])):
                sys.exit(f"FAILED: {name} private visit persisted")
            return records

        saved = phase("upgrade", home, ["/map", FORM, "/review", "/private", "/slow"])
        check_session(saved["session.snapshot"], origin, True)
        if (root / "inventory.csv").read_bytes() != PAYLOAD:
            sys.exit("FAILED: incomplete download after cancelled Quit")
        interrupted = phase("clean", home, ["/map", FORM, "/review"])
        check_session(interrupted["session.snapshot"], origin, False)
        cleared = phase("recover", home, ["/map", "/review"])
        if "session.snapshot" in cleared or cleared.get("history.visits"):
            sys.exit("FAILED: cleared history or recovery survived Quit")
        phase("cleared", home, [FORM])
        phase("reimport", root / "empty", [])
