"""Synthetic browser exports and a loopback tripwire for unintended loads."""

import os
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from fixtures.serve import serve


class Tripwire(BaseHTTPRequestHandler):
    requests = 0

    def handle(self):
        Tripwire.requests += 1


def launch(home, phase):
    env = dict(os.environ, VEIN_TEST_HOME=str(home), VEIN_HTML_PHASE=phase)
    subprocess.run(["/bin/bash", "tests/support/run-app.sh", sys.argv[1], "tests/BookmarkHTML.m"],
                   env=env, check=True)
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
    launch(home, "import")
    launch(home, "reopen")
