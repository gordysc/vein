import unittest
from http.client import HTTPConnection
from urllib.parse import urlsplit

from sites import REPORT, sites


def request(site, path, body=None, cookie=""):
    connection = HTTPConnection(urlsplit(site).netloc, timeout=5)
    try:
        connection.request("POST" if body is not None else "GET", path, body, {"Cookie": cookie})
        response = connection.getresponse()
        return response.status, response.headers, response.read()
    finally:
        connection.close()


class SitesTest(unittest.TestCase):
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
