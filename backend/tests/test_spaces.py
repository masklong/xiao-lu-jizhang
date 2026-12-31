"""从 HTTP 入口核对空间授权与跨模块写入的事务边界。"""

import secrets
import sqlite3
from contextlib import closing
from uuid import uuid4

from .support import LedgerHTTPTestCase


class SpaceTests(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        login = dict(username="小安", password=secrets.token_hex(12))
        self.token = self.call("POST", "register", login)["token"]

    def test_primary_book_failure_rolls_back_space_and_membership(self):
        # 在家庭与关联已写入、主账本尚未落库时中断，重试应能沿用同一请求编号。
        request = dict(id=str(uuid4()), name="创建者")
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("""CREATE TRIGGER reject_book BEFORE INSERT ON books
                          BEGIN SELECT RAISE(ABORT,'test'); END""")
        self.call("POST", "spaces/create", request, self.token, 503)
        self.assertEqual(self.call("GET", "family", token=self.token)["links"], [])
        with closing(sqlite3.connect(self.app.path)) as db, db:
            for table in ("families", "members", "books"):
                self.assertEqual(db.execute(f"SELECT count(*) FROM {table}").fetchone()[0], 1)
            db.execute("DROP TRIGGER reject_book")
        owner = self.call("POST", "spaces/create", request, self.token)
        home = "spaces/" + owner["id"] + "/workspace"
        primary, = self.call("GET", home, token=self.token)["books"]
        self.assertTrue(primary["primary"])
        self.assertEqual(primary["name"], "家庭账本")

    def test_removal_and_anonymization_commit_together(self):
        owner = self.call("POST", "create", dict(name="甲"))
        guest = self.call("POST", "spaces/join", dict(name="乙", code=owner["code"], id=str(uuid4())), self.token)
        prefix = "spaces/" + guest["id"] + "/"
        self.call("POST", prefix + "entries", self.item, self.token)
        original = self.call("GET", prefix + "workspace", token=self.token, base="full")
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("""CREATE TRIGGER reject_author BEFORE UPDATE OF author ON entries
                          BEGIN SELECT RAISE(ABORT,'test'); END""")
        self.call("DELETE", "members/" + guest["id"], token=owner["token"], expect=503)
        self.assertEqual(self.call("GET", prefix + "workspace", token=self.token, base="full"), original)
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("DROP TRIGGER reject_author")
        self.call("DELETE", "members/" + guest["id"], token=owner["token"])
        self.call("GET", prefix + "workspace", token=self.token, expect=410)
        after = self.call("GET", "workspace", token=owner["token"], base=original["version"])
        entry, = after["entries"]
        self.assertNotEqual(after["version"], original["version"])
        self.assertEqual((entry["author"], entry["memberId"], entry["revision"]), ("已退出成员", None, 2))

    def test_revoked_space_cannot_fall_back_to_personal_or_another_family(self):
        first, second = [self.call("POST", "spaces/create", dict(name=name, id=str(uuid4())), self.token)
                         for name in ("甲", "乙")]
        prefix = "spaces/" + first["id"] + "/"
        other = "spaces/" + second["id"] + "/"
        self.call("POST", other + "entries", self.item, self.token)
        self.call("DELETE", prefix + "me", token=self.token)
        # 即使请求正文带着另一个合法的家庭标识，也不能重新选择授权范围。
        invalid = dict(self.item, family=second["family"])
        for path in ("entries", "workspace/todos", "workspace/catalog"):
            self.call("POST", prefix + path, invalid, self.token, 410)
        for path in ("family", "workspace", "excel"):
            self.call("GET", prefix + path, token=self.token, expect=410)
        self.assertEqual(self.call("GET", "entries", token=self.token), [])
        entry, = self.call("GET", other + "entries", token=self.token)
        self.assertEqual((entry["id"], entry["author"]), (self.item["id"], "乙"))
