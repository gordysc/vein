"""Exercise the same command wrapper a browser smoke test uses."""

import os
import socket
import subprocess
import sys
import unittest
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler
from urllib.parse import urlsplit

from serve import serve


def probe():
    url = urlsplit(os.environ["VEIN_FIXTURE_URL"])
    if url.hostname != "127.0.0.1" or not url.port or url.path != "/":
        sys.exit("expected a temporary loopback URL")
    client = HTTPConnection(url.hostname, url.port, timeout=5)
    client.request("GET", "/")
    response = client.getresponse()
    if response.status != 200 or b"<title>Vein fixture</title>" not in response.read():
        sys.exit("missing fixture")
    client.request("GET", "/README.md?private-marker")
    if client.getresponse().status != 404:
        sys.exit("unexpected route")
    print(url.port)


class FixtureTest(unittest.TestCase):
    def test_independent_origins_close_on_exception(self):
        class CustomPage(BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(204)
                self.end_headers()

        with self.assertRaisesRegex(RuntimeError, "abort"):
            with serve() as first, serve(CustomPage) as second:
                self.assertNotEqual(first, second)
                client = HTTPConnection(urlsplit(second).netloc, timeout=5)
                client.request("GET", "/")
                self.assertEqual(client.getresponse().status, 204)
                raise RuntimeError("abort")

        for url in first, second:
            with self.assertRaises(ConnectionRefusedError):
                socket.create_connection(("127.0.0.1", urlsplit(url).port), timeout=2)

    def test_status_and_teardown(self):
        for status in (0, 42):
            with self.subTest(status=status):
                result = subprocess.run(
                    [sys.executable, "tests/fixtures/serve.py",
                     sys.executable, "-B", __file__, "probe", str(status)],
                    capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode, status)
                self.assertEqual(result.stderr, "")
                with self.assertRaises(ConnectionRefusedError):
                    socket.create_connection(("127.0.0.1", int(result.stdout)), timeout=2)


if __name__ == "__main__":
    if sys.argv[1:2] == ["probe"]:
        probe()
        sys.exit(int(sys.argv[2]))
    unittest.main()
