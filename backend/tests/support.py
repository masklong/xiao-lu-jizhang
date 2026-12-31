"""每个用例独占临时数据库和本机端口。"""

import json
import os
import tempfile
import threading
import unittest
from http.client import HTTPConnection
from unittest.mock import patch
from uuid import uuid4

from backend import server


class LedgerHTTPTestCase(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        env = patch.dict(os.environ, DB_PATH=temp.name + "/test.db", LEDGER_REQUIRE_EXISTING="0")
        env.start()
        self.addCleanup(env.stop)
        self.app = server.make_server("127.0.0.1", 0)
        threading.Thread(target=self.app.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(self.app.server_close)
        self.addCleanup(self.app.shutdown)
        self.item = dict(id=str(uuid4()).upper(), amount=2180, kind="expense",
                         category="餐饮", date="2026-02-28", note="早餐")

    def call(self, method, path, body=None, token="", expect=200, revision=None, base=None):
        client = HTTPConnection(*self.app.server_address, timeout=5)
        try:
            headers = {"Authorization": "Bearer " + token}
            if revision is not None:
                headers["If-Match"] = f'"{revision}"'
            if base is not None:
                headers["X-Workspace-Version"] = base
            client.request(method, "/api/" + path, json.dumps(body), headers)
            response = client.getresponse()
            data = json.loads(response.read())
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            self.assertIn(response.status, (expect,) if isinstance(expect, int) else expect)
            if response.status != 200:
                self.assertEqual(set(data), {"error"})
            return data
        finally:
            client.close()
