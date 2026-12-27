import unittest
from http.client import HTTPConnection
from urllib.parse import urlsplit

from sites import REPORT, sites
from upgrade import FORM, LAST_ROW, PAYLOAD, check_bookmarks, check_session, inventory


def request(site, path, body=None, cookie=""):
    connection = HTTPConnection(urlsplit(site).netloc, timeout=5)
    try:
        connection.request("POST" if body is not None else "GET", path, body, {"Cookie": cookie})
        response = connection.getresponse()
        return response.status, response.headers, response.read()
    finally:
        connection.close()


class SitesTest(unittest.TestCase):
    def test_upgrade_checkpoints(self):
        with inventory() as (origin, counts):
            self.assertIn(b"<input", request(origin, FORM)[2])
            self.assertEqual(request(origin, "/select", "")[0], 204)
            self.assertEqual(request(origin, "/review")[0], 200)
            self.assertEqual(request(origin, "/select", "")[0], 409)
            connection = HTTPConnection(urlsplit(origin).netloc, timeout=5)
            try:
                connection.request("GET", "/slow")
                response = connection.getresponse()
                self.assertIn("attachment", response.headers["Content-Disposition"])
                self.assertEqual(response.read(len(PAYLOAD) - len(LAST_ROW)), PAYLOAD[:-len(LAST_ROW)])
                self.assertEqual(request(origin, "/resume", "")[0], 204)
                self.assertEqual(response.read(), LAST_ROW)
            finally:
                connection.close()
            self.assertEqual(counts, {FORM: 1, "/review": 1, "/slow": 1})
            self.assertEqual(request(origin, "/500")[0], 404)
            self.assertEqual(counts["unexpected"], 1)

    def test_reject_changed_tree(self):
        # A round trip can agree with itself even if both copies are wrong.
        rows = [
            dict(id="a", parent="", title="Zürich", url="city"),
            dict(id="b", parent="", title="A map", url="map#north"),
            dict(id="c", parent="", title="Stock & orders"),
            dict(id="d", parent="c", title="Review", url="review"),
            dict(id="e", parent="c", title="Today"),
            dict(id="f", parent="e", title="Réserve 東京", url="editor?item=pen&count=3#entry"),
        ]
        check_bookmarks(rows, "")
        for change in (dict(parent="c"), dict(title="New quantity"), dict(url="editor")):
            with self.subTest(change=change), self.assertRaisesRegex(SystemExit, "FAILED: bookmark"):
                check_bookmarks(rows[:-1] + [dict(rows[-1], **change)], "")

    def test_reject_private_deferred_destination(self):
        front = dict(selected=1, pinned=[0], tabs=["editor?item=pen&count=3#draft", "review"])
        back = dict(selected=1, tabs=["city", "map"])
        snapshot = dict(clean=False, windows=[front, back])
        check_session(snapshot, "", False)
        back["tabs"][0] = "private"
        with self.assertRaisesRegex(SystemExit, "FAILED: saved session"):
            check_session(snapshot, "", False)

    def test_journey(self):
        with sites() as (desk, identity):
            status, headers, _ = request(desk, "/")
            self.assertEqual((status, headers["Location"]), (302, "/signin"))
            self.assertIn(identity.encode(), request(desk, "/signin")[2])
            self.assertEqual(request(identity, "/", "user=nope")[0], 403)
            self.assertEqual(request(desk, "/session", "result=approved")[0], 403)
            self.assertIn(desk[:-1].encode(), request(identity, "/", "user=demo")[2])
            self.assertEqual(request(desk, "/session", "result=rejected")[0], 403)
            status, headers, _ = request(desk, "/session", "result=approved")
            self.assertEqual((status, headers["Location"]), (303, "/desk/"))
            cookie = headers["Set-Cookie"].split(";")[0]
            for path in ("/desk/", "/desk/items", "/desk/report"):
                with self.subTest(path=path):
                    self.assertEqual(request(desk, path)[0], 403)
                    self.assertEqual(request(desk, path, cookie=cookie)[0], 200)
            _, headers, body = request(desk, "/desk/report", cookie=cookie)
            self.assertIn("attachment", headers["Content-Disposition"])
            self.assertEqual(body, REPORT)
            status, headers, _ = request(desk, "/desk/logout", "", cookie)
            self.assertEqual((status, headers["Location"]), (303, "/signed-out"))
            self.assertIn("Max-Age=0", headers["Set-Cookie"])
            for sent, expected in ((cookie, "present"), ("", "absent")):
                status, headers, _ = request(desk, "/desk/items", cookie=sent)
                self.assertEqual((status, headers["X-Desk-Cookie"]), (403, expected))
            self.assertEqual(request(desk, "/session", "result=approved")[0], 403)


if __name__ == "__main__":
    unittest.main()
