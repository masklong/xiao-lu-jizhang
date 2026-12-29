import io
import json
import os
import secrets
import sqlite3
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, redirect_stderr
from http.client import HTTPConnection
from unittest.mock import patch
from uuid import uuid4

import server


class LedgerHTTPTestCase(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        env = patch.dict(os.environ, DB_PATH=temp.name + "/test.db", LEDGER_CREATE_KEY="")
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


class LedgerTest(LedgerHTTPTestCase):
    def test_setup_reports_only_key_requirement(self):
        self.assertEqual(self.call("GET", "setup"), {"requiresCreateKey": False})
        self.app.create_key = secrets.token_hex(16)
        self.assertEqual(self.call("GET", "setup"), {"requiresCreateKey": True})
        self.call("POST", "create", {"name": "甲"}, expect=403)

    def test_owner_cannot_delete_newer_ledger_than_confirmed(self):
        token = self.call("POST", "create", {"name": "甲"})["token"]
        version = self.call("GET", "workspace", token=token, base="full")["version"]
        self.call("POST", "entries", self.item, token)
        self.call("DELETE", "me", token=token, base=version, expect=412)
        current = self.call("GET", "workspace", token=token, base="full")
        self.assertEqual([row["id"] for row in current["entries"]], [self.item["id"]])
        self.assertEqual(self.call("DELETE", "me", token=token, base=current["version"]), {})
        self.call("GET", "workspace", token=token, expect=401)

    def test_family(self):
        a = self.call("POST", "create", {"name": "甲"})
        b = self.call("POST", "join", {"name": "乙", "code": a["code"]})["token"]
        self.call("POST", "join", {"name": "乙", "code": a["code"] + "1"}, expect=403)
        c = self.call("POST", "create", {"name": "丙"})["token"]
        path = "entries/" + self.item["id"]
        saved = self.call("POST", "entries", self.item, a["token"])
        self.assertEqual(saved, dict(self.item, author="甲", revision=1))
        self.call("POST", "entries", self.item, b, 409)
        self.assertEqual(self.call("GET", "entries", token=c), [])
        self.call("PUT", path, self.item, c, 404)
        self.call("DELETE", path, token=c, expect=404)
        self.item.update(kind="income", amount=123)
        self.call("PUT", path, self.item, b, revision=saved["revision"])
        self.assertEqual(self.call("GET", "entries", token=a["token"]),
                         [dict(self.item, author="甲", revision=2)])
        self.call("DELETE", path, token=b, revision=2)
        self.assertEqual(self.call("GET", "entries", token=b), [])

    def test_rejections(self):
        self.call("GET", "entries", expect=401)
        token = self.call("POST", "create", {"name": "甲"})["token"]
        for changes in [dict(amount=0), dict(amount=True), dict(amount=0.1),
                        dict(date="2026-02-29"), dict(kind="x"), dict(category=" "),
                        dict(note="字" * 501), dict(amount=10**12), dict(id="无效标识")]:
            self.call("POST", "entries", dict(self.item, **changes), token, 400)

    def test_conflicts_and_replay(self):
        token = self.call("POST", "create", {"name": "甲"})["token"]
        path = "entries/" + self.item["id"]
        saved = self.call("POST", "entries", self.item, token)
        self.assertEqual(self.call("POST", "entries", self.item, token), saved)
        self.call("POST", "entries", dict(self.item, note="另一笔"), token, 409)
        self.call("PUT", path, self.item, token, 428)
        self.call("DELETE", path, token=token, expect=428)

        # 两台设备同时提交同一版数据，只有一次写入应当成功。
        ready = threading.Barrier(2)

        def edit(amount):
            ready.wait(timeout=3)
            return self.call("PUT", path, dict(self.item, amount=amount), token, (200, 409), 1)

        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(edit, [100, 200]))
        saved, = [result for result in results if "error" not in result]
        self.assertEqual(saved["revision"], 2)
        self.assertIn(saved["amount"], (100, 200))
        self.call("DELETE", path, token=token, expect=409, revision=1)
        self.assertEqual(self.call("GET", "entries", token=token), [saved])
        self.call("DELETE", path, token=token, revision=2)
        self.call("POST", "entries", self.item, token, 409)
        self.assertEqual(self.call("GET", "entries", token=token), [])

    def test_owner_recovery_and_rotation(self):
        self.app.create_key = secrets.token_urlsafe(16)
        self.call("POST", "create", {"name": "甲"}, expect=403)
        self.call("POST", "create", {"name": "甲", "createKey": "错误"}, expect=403)
        a = self.call("POST", "create", {"name": "甲", "createKey": self.app.create_key})
        self.assertTrue(a["owner"])
        self.assertEqual(a["name"], "甲")
        code = self.call("POST", "invite", {}, a["token"])["code"]
        self.call("POST", "join", {"name": "乙", "code": a["code"]}, expect=403)
        b = self.call("POST", "join", {"name": "乙", "code": code.lower()})
        self.assertFalse(b["owner"])
        self.assertNotIn("recoveryCode", b)
        self.call("POST", "invite", {}, b["token"], 403)
        self.call("POST", "recovery", {}, b["token"], 403)

        reset = self.call("POST", "recovery", {}, a["token"])
        self.call("POST", "recover", {"recoveryCode": a["recoveryCode"]}, expect=403)
        restored = self.call("POST", "recover", reset)
        self.assertTrue(restored["owner"])
        self.assertEqual(restored["name"], "甲")
        self.call("GET", "family", token=a["token"], expect=401)
        self.call("POST", "join", {"name": "丙", "code": code}, expect=403)
        members = self.call("GET", "family", token=restored["token"])["members"]
        self.assertEqual(len(members), 2)
        self.assertTrue(members[0]["owner"] and members[0]["current"])
        self.assertFalse(members[1]["owner"] or members[1]["current"])
        self.assertEqual(set(members[1]), {"name", "id", "owner", "current"})
        self.call("GET", "family", token=b["token"])

    def test_removal_and_deletion(self):
        a = self.call("POST", "create", {"name": "同名"})
        b = self.call("POST", "join", {"name": "同名", "code": a["code"]})
        c = self.call("POST", "create", {"name": "外人"})
        owner, guest = self.call("GET", "family", token=a["token"])["members"]
        target = "members/" + guest["id"]
        self.call("DELETE", "me", token=a["token"], expect=409)
        self.call("DELETE", target, token=c["token"], expect=404)
        self.call("DELETE", "members/" + owner["id"], token=b["token"], expect=403)
        self.call("DELETE", "members/" + owner["id"], token=a["token"], expect=403)
        own = self.call("POST", "entries", self.item, a["token"])
        other = dict(self.item, id=str(uuid4()))
        self.call("POST", "entries", other, b["token"])

        # 撤销令牌、匿名化与换码必须一起成功或一起回滚。
        with closing(sqlite3.connect(self.app.path)) as db:
            db.execute("""CREATE TRIGGER stop_rotation BEFORE UPDATE OF verifier ON families
                          BEGIN SELECT RAISE(ABORT, 'test'); END""")
            self.call("DELETE", target, token=a["token"], expect=503)
            self.assertEqual(self.call("GET", "entries", token=b["token"]),
                             [dict(other, author="同名", revision=1), own])
            db.execute("DROP TRIGGER stop_rotation")
        new = self.call("DELETE", target, token=a["token"])
        self.call("GET", "entries", token=b["token"], expect=401)
        self.call("POST", "join", {"name": "乙", "code": a["code"]}, expect=403)
        self.assertEqual(self.call("GET", "entries", token=a["token"]),
                         [dict(other, author="已退出成员", revision=2), own])
        b = self.call("POST", "join", {"name": "乙", "code": new["code"]})
        self.call("DELETE", "me", token=b["token"])
        self.call("GET", "entries", token=b["token"], expect=401)
        self.call("DELETE", "me", token=a["token"])
        self.call("POST", "join", {"name": "乙", "code": new["code"]}, expect=403)
        self.call("POST", "recover", {"recoveryCode": a["recoveryCode"]}, expect=403)
        self.call("GET", "family", token=c["token"])
        with closing(sqlite3.connect(self.app.path)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM entries").fetchone()[0], 0)

    def test_availability(self):
        self.app.logins = server.LoginLimit(1)
        with patch("server.monotonic", return_value=0):
            self.call("POST", "create", {"name": "甲"})
            self.call("POST", "join", {"name": "乙", "code": "失效"}, expect=429)
        with patch("server.monotonic", return_value=60):
            self.call("POST", "create", {"name": "丙"})
        self.assertEqual(self.call("GET", "health"), {"status": "ok"})
        os.rename(self.app.path, self.app.path + ".disconnected")
        self.call("GET", "health", expect=503)
        self.assertFalse(os.path.exists(self.app.path))

    def test_failed_request_cleanup(self):
        # 线程启动失败时释放并发配额。成功启动后由工作线程自行释放。
        self.app.workers = threading.BoundedSemaphore(1)
        with patch.object(server.ThreadingHTTPServer, "process_request", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                self.app.process_request(None, None)
        self.assertTrue(self.app.workers.acquire(blocking=False))
        self.app.workers.release()

        marker = secrets.token_hex(16)
        captured = io.StringIO()
        with redirect_stderr(captured):
            self.call("POST", "join?code=" + marker, {"name": "甲", "code": marker}, token=marker, expect=403)
        self.assertIn("403", captured.getvalue())
        self.assertTrue(marker not in captured.getvalue())
        self.assertTrue(self.app.workers.acquire(timeout=2))
        self.app.workers.release()

    def test_invalid_legacy_database_rolls_back(self):
        # 非法旧数据须保留原样，防止重启时误判成迁移已完成。
        db_path = self.app.path + ".broken"
        with closing(sqlite3.connect(db_path)) as db, db:
            db.executescript(server.ledger.BASE_SCHEMA)
            db.execute("INSERT INTO members VALUES (?,?,?)", (secrets.token_bytes(32), "不存在", "甲"))
        with self.assertRaises(RuntimeError):
            server.ledger.initialize(db_path)
        with closing(sqlite3.connect(db_path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 0)
            self.assertEqual([row[1] for row in db.execute("PRAGMA table_info(members)")],
                             ["digest", "family", "name"])
            self.assertEqual(db.execute("SELECT name FROM members").fetchall(), [("甲",)])

    def test_legacy_upgrade(self):
        ledger = server.ledger
        db_path = self.app.path + ".old"
        code, salt = secrets.token_hex(10).upper(), secrets.token_bytes(16)
        token = secrets.token_urlsafe(32)
        with closing(sqlite3.connect(db_path)) as db, db:
            db.executescript(ledger.BASE_SCHEMA)
            db.execute("INSERT INTO families VALUES (?,?,?)", (code[:8], salt, ledger.verifier(code, salt)))
            db.execute("INSERT INTO members VALUES (?,?,?)", (ledger.digest(token), code[:8], "甲"))
            db.execute("INSERT INTO members VALUES (?,?,?)", (ledger.digest("guest"), code[:8], "乙"))
            db.execute("INSERT INTO entries VALUES (?,?,?,?,?,?,?,?)", (code[:8], *self.item.values(), "甲"))
        ledger.initialize(db_path)
        ledger.initialize(db_path)
        with closing(sqlite3.connect(db_path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 3)
        self.app.path = db_path
        info = self.call("GET", "family", token=token)
        self.assertTrue(info["owner"])
        self.assertFalse(info["members"][1]["owner"])
        self.assertEqual(self.call("GET", "entries", token=token), [dict(self.item, author="甲", revision=1)])
        self.call("POST", "join", {"name": "丙", "code": code})
        key = self.call("POST", "recovery", {}, token)
        self.call("POST", "recover", key)


if __name__ == "__main__":
    unittest.main()
