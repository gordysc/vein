"""Synthetic browser exports and a loopback tripwire for unintended loads."""

import os
import subprocess
import sys
import tempfile
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Reader(HTMLParser):
    """Read exported lists with Python's independent HTML tokenizer."""

    def __init__(self, path):
        super().__init__()
        self.items = []
        self.stack = [self.items]
        self.title = None
        source = path.read_text(encoding="utf-8")
        assert source.startswith("<!DOCTYPE NETSCAPE-Bookmark-file-1>")
        assert "never-export-profile" not in source and "secret-" not in source
        self.feed(source)
        self.close()
        assert self.stack == [self.items] and self.title is None

    def handle_starttag(self, tag, attrs):
        assert tag in {"meta", "title", "h1", "dl", "p", "dt", "h3", "a"}
        if tag == "dl":
            self.stack.append(self.children)
        elif tag in {"h3", "a"}:
            assert self.title is None
            self.title = ""
            self.children = [] if tag == "h3" else dict(attrs)["href"]
            assert len(attrs) == (tag == "a")
        elif tag == "h1":
            self.children = self.items

    def handle_data(self, data):
        if self.title is not None:
            self.title += data

    def handle_endtag(self, tag):
        if tag == "dl":
            self.stack.pop()
        elif tag in {"a", "h3"}:
            self.stack[-1].append((self.title, self.children))
            self.title = None


class Tripwire(BaseHTTPRequestHandler):
    requests = 0

    def handle(self):
        Tripwire.requests += 1


def launch(home, phase):
    env = dict(os.environ, VEIN_TEST_HOME=str(home), VEIN_HTML_PHASE=phase)
    command = ["/bin/bash", "tests/support/run-app.sh", sys.argv[1], "tests/BookmarkHTML.m"]
    if phase == "interrupt":
        result = subprocess.run(command, env=env, capture_output=True)
        lines = result.stderr.splitlines()
        assert result.returncode != 0 and b"Interrupted bookmark write" in lines, result.stderr
        assert lines[-1] == b"Vein test failed (exit -9)", result.stderr
    else:
        subprocess.run(command, env=env, check=True)
    assert Tripwire.requests == 0


with tempfile.TemporaryDirectory() as tmp, serve(Tripwire) as url:
    home = Path(tmp)
    (home / "hostile.html").write_text(f"""<dl>
    <script src="{url}script">fetch('{url}'); '<dt><a href="{url}fake">script</a>'</script>
    <img src="{url}image"><link rel="icon" href="{url}favicon">
    <dt><a data-href="https://wrong.test" title='> href="ignored"' icon_uri="{url}icon"
           HrEf='{url}link' onclick="fetch('{url}')">Inert</a>
    <dt><a href="javascript:alert(1)">Script</a>
    <dt><a href="file:///tmp/example">File</a>
    <dt><a href="data:text/html,hi">Data</a>
    <dt><a href="https://user:pass&#64;example.test/">Credentials</a>
    <dt><a href="https://user@example.test/">User</a>
    <dt><a href="relative">Relative</a>
    <dt><a>Missing</a>
    </dl>""", encoding="utf-8")
    (home / "malformed.html").write_text('<DL><DT><A HREF="https://example.test/">ok</A>'
                                         '<DT><H3>Lost</H3><DL><DT><A HREF="broken')
    (home / "deep.html").write_text("<DL>" + "<DT><H3>x</H3><DL>" * 33 + "</DL>" * 34)
    (home / "depth.html").write_text("<DL><DT><H3></H3><DL><DT><H3>  </H3><DL>" +
                                     "<DT><H3>x</H3><DL>" * 30 + "</DL>" * 33)
    (home / "folders.html").write_text("<DL>" + "<DT><H3>x</H3><DL></DL>" * 4097 + "</DL>")
    (home / "items.html").write_text("<DL>" + "<DT><A>missing</A>" * 50001 + "</DL>")
    (home / "field.html").write_text("<DL><DT><H3>" + "x" * 65537 + "</H3><DL></DL></DL>")
    (home / "escaped.html").write_text('<DL><DT><A HREF="https://example.test/">' +
                                       "&quot;" * 11000 + '</A><DT><A HREF="https://example.test/' +
                                       "x" * 65536 + '">Too long</A></DL>')
    (home / "encoding.html").write_bytes(b"<DL><DT><H3>\xff</H3><DL></DL></DL>")
    with (home / "oversize.html").open("wb") as file:
        file.write(b"<DL></DL>".ljust(16 * 1024 * 1024 + 1))
    launch(home, "empty")
    launch(home, "import")
    launch(home, "reopen")

    assert Reader(home / "empty.html").items == []
    destination = "https://example.test/?a=1&b=2#here"
    assert Reader(home / "roundtrip.html").items == [
        ("Original", "https://example.test/"),
        ("Café & 東京", [
            ("""🌱 <b> "one" 'two'""", destination),
            ("Nested", [("Same address, different folder", destination)]),
        ]),
        ("Last", "http://example.test/last"),
        ("Favorites", [("A &amp; B", "https://example.test/a%20b")]),
        ("Favorites", [("Second", "https://example.test/a%20b")]),
        ("Other Bookmarks", [("Moon 🌙", "http://example.test/firefox"), ("Empty", [])]),
        ("Inert", url + "link"),
    ]
    assert Reader(home / "many.html").items == [
        ('<Folder> & "Quotes"', [(f"Page {i}", f"https://example.test/{i}") for i in range(5000)])
    ]

    # Isolate the killed process from the clean relaunch checks above.
    with tempfile.TemporaryDirectory() as directory:
        destination = Path(directory) / "interrupted.html"
        original = (home / "roundtrip.html").read_bytes()
        destination.write_bytes(original)
        before = destination.stat()
        launch(Path(directory), "interrupt")
        # The size limit is process-wide. Require the interrupted export's
        # header in a partial sibling, independent of the temporary filename.
        partials = (path.read_bytes() for path in destination.parent.iterdir()
                    if path.is_file() and path != destination)
        assert original[:64] in partials, "Missing partial bookmark export"
        assert destination.read_bytes() == original
        assert os.path.samestat(before, destination.stat())
