import json
import os
import tempfile
import threading
import unittest
from http.client import HTTPConnection
from unittest.mock import patch
from uuid import uuid4

import server


class LedgerTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        env = patch.dict(os.environ, DB_PATH=temp.name + "/test.db")
        env.start()
        self.addCleanup(env.stop)
        self.app = server.make_server("127.0.0.1", 0)
        threading.Thread(target=self.app.serve_forever, daemon=True).start()
        self.addCleanup(self.app.server_close)
        self.addCleanup(self.app.shutdown)
        self.item = dict(id=str(uuid4()).upper(), amount=2180, kind="expense",
                         category="餐饮", date="2026-02-28", note="早餐")

    def call(self, method, path, body=None, token="", expect=200):
        client = HTTPConnection(*self.app.server_address, timeout=5)
        try:
            client.request(method, "/api/" + path, json.dumps(body),
                           {"Authorization": "Bearer " + token})
            response = client.getresponse()
            data = json.loads(response.read())
            self.assertEqual(response.status, expect, data)
            return data
        finally:
            client.close()

    def test_family(self):
        a = self.call("POST", "create", {"name": "甲"})
        b = self.call("POST", "join", {"name": "乙", "code": a["code"]})["token"]
        self.call("POST", "join", {"name": "乙", "code": a["code"] + "1"}, expect=403)
        c = self.call("POST", "create", {"name": "丙"})["token"]
        path = "entries/" + self.item["id"]
        self.call("POST", "entries", self.item, a["token"])
        self.call("POST", "entries", self.item, b, 409)
        self.assertEqual(self.call("GET", "entries", token=c), [])
        self.call("PUT", path, self.item, c, 404)
        self.call("DELETE", path, token=c, expect=404)
        self.item.update(kind="income", amount=123)
        self.call("PUT", path, self.item, b)
        self.assertEqual(self.call("GET", "entries", token=a["token"]),
                         [dict(self.item, author="甲")])
        self.call("DELETE", path, token=b)
        self.assertEqual(self.call("GET", "entries", token=b), [])

    def test_rejections(self):
        self.call("GET", "entries", expect=401)
        token = self.call("POST", "create", {"name": "甲"})["token"]
        for changes in [dict(amount=0), dict(amount=True), dict(amount=0.1),
                        dict(date="2026-02-29"), dict(kind="x"), dict(category=" ")]:
            self.call("POST", "entries", dict(self.item, **changes), token, 400)


if __name__ == "__main__":
    unittest.main()
