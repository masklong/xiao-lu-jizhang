import io
import json
import os
import secrets
import sqlite3
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, redirect_stderr
from http.client import HTTPConnection
from unittest.mock import patch
from uuid import uuid4

from backend import server
from backend.xiaolu import database
from backend.xiaolu.spaces import families, identity
from .support import LedgerHTTPTestCase, remove_v9


class LedgerTest(LedgerHTTPTestCase):
    def test_setup_reports_only_key_requirement(self):
        self.assertEqual(self.call("GET", "setup"), {"requiresCreateKey": False})
        self.assertTrue(self.call("POST", "create", {"name": "甲"})["owner"])

    def test_personal_login_isolated_and_revocable(self):
        credentials = dict(username="Lin", password=secrets.token_hex(12))
        first = self.call("POST", "register", credentials)
        self.assertTrue(first["personal"])
        self.assertEqual(first["code"], "")
        self.assertNotIn("recoveryCode", first)
        token = first["token"]
        self.call("POST", "invite", {}, token, 403)
        self.call("POST", "recovery", {}, token, 403)
        self.call("POST", "register", dict(credentials, username="LIN"), expect=409)
        self.call("POST", "login", dict(credentials, password="wrong-pass"), expect=403)
        self.call("POST", "login", dict(credentials, username="unknown"), expect=403)
        self.call("POST", "register", dict(credentials, password="short"), expect=400)
        self.call("POST", "entries", self.item, token)
        for other in (self.call("POST", "create", {"name": "Lin"}),
                      self.call("POST", "register", dict(credentials, username="Other"))):
            self.assertEqual(self.call("GET", "entries", token=other["token"]), [])
        new = self.call("POST", "login", dict(credentials, username="lin"))["token"]
        self.assertEqual(self.call("GET", "entries", token=token)[0]["id"], self.item["id"])
        self.call("DELETE", "session", token=token)
        self.call("GET", "entries", token=token, expect=401)
        snapshot = self.call("GET", "workspace", token=new, base="full")
        self.assertEqual(snapshot["books"][0]["name"], "个人账本")
        self.assertEqual(snapshot["entries"][0]["id"], self.item["id"])
        self.call("DELETE", "me", token=new, base=snapshot["version"])
        self.call("POST", "login", credentials, expect=403)
        self.call("GET", "workspace", token=new, expect=401)

    def test_deployment_rejects_missing_and_empty_storage(self):
        path = self.app.path + ".missing"
        with patch.dict(os.environ, DB_PATH=path, LEDGER_REQUIRE_EXISTING="1"):
            with self.assertRaises(sqlite3.OperationalError):
                server.make_server("127.0.0.1", 0)
            self.assertFalse(os.path.exists(path))
            with open(path, "xb"):
                pass
            with self.assertRaises(RuntimeError):
                server.make_server("127.0.0.1", 0)
            self.assertEqual(os.path.getsize(path), 0)

    def test_upgrade_v3_keeps_family_and_workspace_version(self):
        owner = self.call("POST", "create", {"name": "甲"})
        self.call("POST", "entries", self.item, owner["token"])
        previous = self.call("GET", "workspace", token=owner["token"], base="full")
        with closing(sqlite3.connect(self.app.path)) as db, db:
            remove_v9(db)
            db.execute("DROP TABLE family_links")
            db.execute("DROP TABLE catalog")
            db.execute("DROP TABLE identities")
            db.execute("PRAGMA user_version=3")
        database.initialize(self.app.path, create=False)
        self.assertEqual(self.call("GET", "workspace", token=owner["token"], base="full"), previous)
        self.call("POST", "join", {"name": "乙", "code": owner["code"]})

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

    def test_fastapi_body_limits_and_object_contract(self):
        # 对象以外的 JSON、非整数金额和超限正文都应在落库前拒绝。
        token = self.call("POST", "create", {"name": "甲"})["token"]
        for body in (None, [self.item], "内容", dict(self.item, amount="300")):
            self.call("POST", "entries", body, token, 400)
        self.assertEqual(self.call("GET", "entries", token=token), [])
        for path, size in [("entries", 16385), ("excel/import", 8 * 1024 * 1024 + 1)]:
            with closing(HTTPConnection(*self.app.server_address, timeout=3)) as client:
                # 只发送声明长度，验证在读取大文件之前就能返回。
                client.putrequest("POST", "/api/" + path)
                client.putheader("Content-Length", size)
                client.endheaders()
                response = client.getresponse()
                self.assertEqual(response.status, 413)
                self.assertEqual(response.getheader("Cache-Control"), "no-store")
                self.assertEqual(json.load(response), {"error": "请求长度无效"})
        self.assertEqual(self.call("GET", "health"), {"status": "ok"})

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
        a = self.call("POST", "create", {"name": "甲"})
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
        with patch.object(server, "monotonic", return_value=0):
            self.call("POST", "create", {"name": "甲"})
            self.call("POST", "join", {"name": "乙", "code": "失效"}, expect=429)
        with patch.object(server, "monotonic", return_value=60):
            self.call("POST", "create", {"name": "丙"})
        self.assertEqual(self.call("GET", "health"), {"status": "ok"})
        os.rename(self.app.path, self.app.path + ".disconnected")
        self.call("GET", "health", expect=503)
        self.assertFalse(os.path.exists(self.app.path))

    def test_failed_request_cleanup(self):
        # 工作线程提交失败和超出配额时，后续请求仍能正常处理。
        self.app.workers = threading.BoundedSemaphore(1)
        with patch.object(server, "run_in_threadpool", side_effect=RuntimeError):
            self.call("GET", "health", expect=500)
        with self.app.workers:
            self.call("GET", "health", expect=503)
        self.assertEqual(self.call("GET", "health"), {"status": "ok"})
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
            db.executescript(database.BASE_SCHEMA)
            db.execute("INSERT INTO members VALUES (?,?,?)", (secrets.token_bytes(32), "不存在", "甲"))
        with self.assertRaises(RuntimeError):
            database.initialize(db_path)
        with closing(sqlite3.connect(db_path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 0)
            self.assertEqual([row[1] for row in db.execute("PRAGMA table_info(members)")],
                             ["digest", "family", "name"])
            self.assertEqual(db.execute("SELECT name FROM members").fetchall(), [("甲",)])

    def test_legacy_upgrade(self):
        db_path = self.app.path + ".old"
        code, salt = secrets.token_hex(10).upper(), secrets.token_bytes(16)
        token = secrets.token_urlsafe(32)
        with closing(sqlite3.connect(db_path)) as db, db:
            db.executescript(database.BASE_SCHEMA)
            db.execute("INSERT INTO families VALUES (?,?,?)", (code[:8], salt, families.verifier(code, salt)))
            db.execute("INSERT INTO members VALUES (?,?,?)", (identity.digest(token), code[:8], "甲"))
            db.execute("INSERT INTO members VALUES (?,?,?)", (identity.digest("guest"), code[:8], "乙"))
            db.execute("INSERT INTO entries VALUES (?,?,?,?,?,?,?,?)", (code[:8], *self.item.values(), "甲"))
        database.initialize(db_path)
        database.initialize(db_path)
        with closing(sqlite3.connect(db_path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 9)
        self.app.path = db_path
        info = self.call("GET", "family", token=token)
        self.assertTrue(info["owner"])
        self.assertFalse(info["members"][1]["owner"])
        self.assertEqual(self.call("GET", "entries", token=token), [dict(self.item, author="甲", revision=1)])
        # v0 只有昵称。即使当下没有重名，也不能自动绑定到一个新成员身份。
        self.assertIsNone(self.call("GET", "workspace", token=token)["entries"][0]["memberId"])
        self.call("POST", "join", {"name": "丙", "code": code})
        key = self.call("POST", "recovery", {}, token)
        self.call("POST", "recover", key)


if __name__ == "__main__":
    unittest.main()
