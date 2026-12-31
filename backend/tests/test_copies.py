"""主动复制的回执、事务、版本和隔离。"""

import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from uuid import uuid4

from .support import LedgerHTTPTestCase


def uid():
    return str(uuid4())


class CopyTests(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        self.host = self.call("POST", "create", dict(name="创建者"))
        self.token = self.call("POST", "join", dict(name="小满", code=self.host["code"]))["token"]
        info = self.call("GET", "family", token=self.token)
        self.version = info["access"]["version"]
        self.before = self.call("GET", "workspace", token=self.token, base="full")
        source, account = uid(), uid()
        self.data = dict(id=uid(), member=info["access"]["id"], version=self.before["version"],
                         access=self.version, profile=info["profile"]["revision"],
                         book=dict(id=source, name="家庭出游", icon="car"),
                         entries=[dict(self.item, bookId=source, accountId=account,
                                       splits=[dict(category="餐饮", amount=1000), dict(category="交通", amount=1180)])],
                         catalog=[], accounts=[dict(id=account, name="零钱", kind="cash", opening=0)],
                         budgets=[dict(id=uid(), bookId=source, period="2026", amount=9000)])
        self.path = "copies/" + self.data["id"]

    def copy(self, expect=200, **updates):
        return self.call("POST", "copies", dict(self.data, **updates), self.token, expect, version=self.version)

    def test_concurrent_replay_and_lost_response(self):
        with ThreadPoolExecutor(2) as pool:
            first, replay = pool.map(lambda _: self.copy(), range(2))
        self.assertEqual(first, replay)
        self.assertEqual(self.call("GET", self.path, token=self.token), first)
        self.call("GET", self.path, token=self.host["token"], expect=404)
        self.copy(409, budgets=[])
        after = self.call("GET", "workspace", token=self.token, base="full")
        self.copy(409, id=uid(), version=after["version"])
        self.assertEqual(len(after["entries"]), 1)
        self.assertEqual(first["expense"], 2180)
        self.assertEqual(after["entries"][0]["splits"], self.data["entries"][0]["splits"])
        self.assertEqual(after["entries"][0]["accountId"], after["accounts"][0]["id"])
        self.assertEqual(after["entries"][0]["bookId"], after["budgets"][0]["bookId"])

    def test_interrupted_receipt_and_conflicts(self):
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("CREATE TRIGGER interrupt BEFORE INSERT ON copy_receipts BEGIN SELECT RAISE(ABORT,'test'); END")
        self.copy(503)
        self.call("GET", self.path, token=self.token, expect=404)
        self.assertEqual(self.call("GET", "workspace", token=self.token, base="full"), self.before)
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("DROP TRIGGER interrupt")
        self.copy(422, entries=[dict(self.data["entries"][0], accountId=uid())])
        self.call("POST", "entries", self.item, self.token)
        self.copy(412)
        self.call("POST", "family/permissions", dict(member=self.data["member"], revision=self.data["profile"],
                  permissions=["read"], role="member"), self.host["token"])
        self.copy(403)
        self.call("GET", self.path, token=self.token, expect=403)
        self.assertEqual(len(self.call("GET", "workspace", token=self.host["token"])["books"]), 1)
