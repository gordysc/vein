"""Manual V2 fixture. Count requests by fixed labels without recording inputs."""

import sys
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from threading import Lock

from check_artifacts import check_export

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from fixtures.serve import serve


PAGES = {"/VeinRegular85": "regular", "/VeinPrivate85": "private",
         "/VeinClear85": "clear", "/VeinDeferred85": "deferred",
         "/VeinExport85": "saved"}
DOWNLOAD = "/VeinPrivate85/download"


@contextmanager
def switching(directory):
    counts = dict.fromkeys([*PAGES.values(), "download", "other"], 0)
    lock = Lock()

    class Site(BaseHTTPRequestHandler):
        def handle(self):
            try:
                super().handle()
            except (ConnectionResetError, BrokenPipeError):
                # Navigation can be cancelled after the request was counted.
                pass

        def parse_request(self):
            if not super().parse_request():
                return False
            label = "other"
            if self.command == "GET":
                label = "download" if self.path == DOWNLOAD else PAGES.get(self.path, "other")
            with lock:
                counts[label] += 1
            return True

        def do_GET(self):
            if self.path == DOWNLOAD:
                body = b"saved file"
                self.send_response(200)
                self.send_header("Content-Disposition", 'attachment; filename="saved.txt"')
                self.send_header("Content-Type", "application/octet-stream")
            elif self.path in PAGES:
                title = self.path[1:]
                body = f"<!doctype html><title>{title}</title><h1>{title}</h1>".encode()
                if PAGES[self.path] == "private":
                    body += f'<a href="{DOWNLOAD}">Save file</a>'.encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
            else:
                self.send_error(404)
                return
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    def snapshot():
        with lock:
            return counts.copy()

    with serve(Site) as origin:
        with (directory / "preview.html").open("x", encoding="utf-8") as file:
            file.write(f'''<DL>
<script src="{origin}script"></script><img src="{origin}image">
<DT><A HREF="{origin}preview" ICON_URI="{origin}icon">Preview</A>
</DL>''')
        yield origin, snapshot


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Supply a fresh disposable directory.")
    directory = Path(sys.argv[1])
    failed = False
    try:
        with switching(directory) as (origin, snapshot):
            print(f"Fixture root {origin}")
            print("Press Return for totals, enter verify to check export.html or stop to finish.")
            for line in sys.stdin:
                if line.strip() == "stop":
                    break
                if line.strip() == "verify":
                    try:
                        check_export(directory / "export.html", origin)
                    except SystemExit as error:
                        failed = True
                        print(error, file=sys.stderr)
                    else:
                        print("Only the expected bookmark was exported.")
                print(" ".join(f"{label}={count}" for label, count in snapshot().items()), flush=True)
    except OSError:
        sys.exit("Cannot prepare the disposable fixture.")
    if failed:
        sys.exit(1)
