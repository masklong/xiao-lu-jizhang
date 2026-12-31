"""在独立 SQLite 和真实 HTTP 上核对账号、归属与回滚。"""

import secrets
import sqlite3
from contextlib import closing
from unittest.mock import patch
from uuid import uuid4

from backend.xiaolu import database
from backend.xiaolu.spaces import access

from .support import LedgerHTTPTestCase, remove_v9


class AccountTests(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        self.login = dict(username="小满", password=secrets.token_hex(12))
        self.first = self.call("POST", "register", dict(self.login, device="手机"))
        self.token = self.first["token"]

    def test_devices_and_expiry(self):
        second = self.call("POST", "login", dict(self.login, device="平板"))
        self.assertEqual(second["accountId"], self.first["accountId"])
        devices = self.call("GET", "account/devices", token=second["token"])["devices"]
        self.assertEqual([(d["device"], d["current"]) for d in devices], [("平板", True), ("手机", False)])
        self.assertTrue(all(d["expires"] - d["created"] == 90 * 86400 for d in devices))
        path = "account/devices/" + devices[1]["id"]
        other = self.call("POST", "register", dict(self.login, username="另一人"))
        self.call("DELETE", path, token=other["token"], expect=404)
        self.call("POST", "entries", self.item, self.token)
        self.call("DELETE", path, token=second["token"])
        self.call("GET", "workspace", token=self.token, expect=401)
        self.assertEqual(self.call("GET", "entries", token=second["token"])[0]["id"], self.item["id"])
        with patch("backend.xiaolu.spaces.identity.time", return_value=devices[0]["expires"]):
            self.call("GET", "family", token=second["token"], expect=401)

    def test_secret_rotation_and_one_use_recovery(self):
        other = self.call("POST", "login", self.login)["token"]
        self.call("POST", "account/key", dict(password="invalid-pass"), self.token, 403)
        key = self.call("POST", "account/key", self.login, self.token)
        change = dict(self.login, newPassword=secrets.token_hex(12))
        self.call("POST", "account/password", change, self.token)
        self.call("GET", "family", token=other, expect=401)
        self.call("POST", "login", self.login, expect=403)
        self.call("POST", "account/reset", dict(change, **key), expect=403)
        key = self.call("POST", "account/key", dict(password=change["newPassword"]), self.token)
        reset = dict(change, **key)
        reset["newPassword"] = secrets.token_hex(12)
        self.call("POST", "account/reset", reset)
        self.call("POST", "account/reset", reset, expect=403)
        self.call("GET", "family", token=self.token, expect=401)
        new = self.call("POST", "login", dict(self.login, password=reset["newPassword"]))
        self.assertEqual(new["accountId"], self.first["accountId"])

    def test_v8_upgrade_with_linked_and_independent_members(self):
        owner = self.call("POST", "create", dict(name="小满"))
        link = self.call("POST", "spaces/join", dict(name="小满", code=owner["code"], id=str(uuid4())), self.token)
        home = "spaces/" + link["id"] + "/"
        self.call("POST", home + "entries", self.item, self.token)
        before = self.call("GET", home + "workspace", token=self.token, base="full")
        with closing(sqlite3.connect(self.app.path)) as db, db:
            remove_v9(db)
            db.execute("PRAGMA user_version=8")
        with patch.object(access, "validate", side_effect=RuntimeError("模拟验证中断")):
            with self.assertRaises(RuntimeError):
                database.initialize(self.app.path, create=False)
        with closing(sqlite3.connect(self.app.path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone(), (8,))
            self.assertIsNone(db.execute("SELECT 1 FROM sqlite_master WHERE name='users'").fetchone())
        database.initialize(self.app.path, create=False)
        self.assertEqual(before, self.call("GET", home + "workspace", token=self.token, base="full"))
        self.assertEqual(before, self.call("GET", "workspace", token=owner["token"], base="full"))
        self.assertEqual(before["entries"][0]["memberId"], link["id"])
        after = self.call("POST", "login", self.login)
        database.initialize(self.app.path, create=False)
        self.assertEqual(self.call("POST", "login", self.login)["accountId"], after["accountId"])
        self.assertEqual(self.call("GET", "entries", token=after["token"]), [])
        self.call("POST", "join", dict(name="小满", code=owner["code"]))
        self.call("POST", "recover", dict(recoveryCode=owner["recoveryCode"]))

    def test_account_limit_does_not_lock_other_users(self):
        with patch("backend.server.monotonic", return_value=10**10):
            for _ in range(10):
                self.call("POST", "account/reset", dict(username="Test", key=secrets.token_hex(16)), expect=403)
            self.call("POST", "login", dict(self.login, username=" test "), expect=429)
            self.call("POST", "login", self.login)
        with patch("backend.server.monotonic", return_value=10**10 + 60):
            self.call("POST", "login", dict(self.login, username="test"), expect=403)
