import subprocess
import sys
import tempfile
import unittest
from http.client import HTTPConnection
from pathlib import Path
from urllib.parse import urlsplit

from switching import switching


class SwitchingTest(unittest.TestCase):
    def test_failed_export_check_keeps_the_fixture_alive_and_fails_on_stop(self):
        with tempfile.TemporaryDirectory() as root:
            result = subprocess.run([sys.executable, "-B", "tests/privacy/switching.py", root],
                                    input=b"verify\n\nstop\n", capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(result.stderr == b"Cannot read the bookmark export.\n")
        self.assertEqual(result.stdout.count(b"other=0"), 2)

    def test_launcher_filters_both_streams_and_rejects_marker_on_success(self):
        for command, expected in (
                ("print('VeinClear27')", b"Synthetic browsing data found in process output.\n"),
                ("import sys; print('raw output'); print('private path', file=sys.stderr); "
                 "sys.exit('Privacy check failed on line 8.')", b"Privacy check failed on line 8.\n")):
            result = subprocess.run([sys.executable, "-B", "tests/privacy/sites.py",
                                     sys.executable, "-c", command], capture_output=True, timeout=10)
            self.assertTrue(result.returncode == 1 and not result.stdout and result.stderr == expected)

    def test_only_known_counters_are_exposed(self):
        with tempfile.TemporaryDirectory() as root, switching(Path(root)) as (origin, counts):
            preview = (Path(root) / "preview.html").read_text()
            for path in ("script", "image", "icon", "preview"):
                self.assertTrue(origin + path in preview)
            self.assertEqual(sum(counts().values()), 0)
            client = HTTPConnection(urlsplit(origin).netloc, timeout=5)
            self.addCleanup(client.close)
            for marker in ("Regular", "Private", "Clear", "Deferred", "Export"):
                client.request("GET", f"/Vein{marker}85")
                response = client.getresponse()
                self.assertEqual(response.status, 200)
                self.assertTrue(f"<title>Vein{marker}85</title>".encode() in response.read())
            client.request("GET", "/VeinPrivate85/download")
            response = client.getresponse()
            self.assertTrue("attachment" in response.getheader("Content-Disposition", ""))
            self.assertTrue(response.read() == b"saved file")
            for method, path in (("GET", "/preview"), ("GET", "/?unsent-query"), ("HEAD", "/VeinRegular85")):
                client.request(method, path)
                client.getresponse().read()
            self.assertTrue(counts() == dict(regular=1, private=1, clear=1, deferred=1,
                                             saved=1, download=1, other=3))


if __name__ == "__main__":
    unittest.main()
