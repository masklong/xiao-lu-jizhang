"""真实 HTTP、独立连接与事务故障注入，覆盖共享计划和记账结果。"""

import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from uuid import uuid4

from backend.xiaolu import database
from .support import LedgerHTTPTestCase, remove_v9


def uid():
    return str(uuid4())


class TodoTests(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        self.owner = self.call("POST", "create", {"name": "甲"})
        self.token = self.owner["token"]
        self.plan = uid()
        self.book = self.read()["books"][0]["id"]
        self.expense = dict(bookId=self.book, category="交通", amount=90000)
        self.spec = dict(title="停车费", unit="month", step=3, start="2027-01-31",
                         minute=540, advance=1, expense=self.expense)

    def read(self):
        return self.call("GET", "workspace", token=self.token, base="full")

    def change(self, action, *, token=None, expect=200, revision=1, **fields):
        data = dict(id=self.plan, action=action, request=uid(), **fields)
        return self.call("POST", "workspace/todos", data, token or self.token, expect, revision, "full")

    def record(self, token=None, expect=200):
        return self.change("record", due="2027-04-30", expense=self.expense, date="2027-05-01",
                           token=token, expect=expect)

    def test_concurrent_and_deleted_entry(self):
        guest = self.call("POST", "join", dict(name="乙", code=self.owner["code"]))["token"]
        before = self.change("create", spec=self.spec)
        self.assertFalse(before["entries"])
        with ThreadPoolExecutor(2) as pool:
            responses = list(pool.map(lambda token: self.record(token, (200, 409)), [guest, self.token]))
        self.assertEqual(sum("error" in item for item in responses), 1)
        saved = self.read()
        self.assertEqual(self.call("GET", "workspace", token=guest, base=before["version"]), saved)
        entry, = saved["entries"]
        result, = saved["todos"]["results"]
        self.assertEqual(result["entryId"], entry["id"])
        self.assertEqual(result["author"], entry["author"])
        self.assertEqual((entry["kind"], entry["amount"], entry["date"]), ("expense", 90000, "2027-05-01"))
        self.call("DELETE", "workspace/entries/" + entry["id"], token=guest, revision=1)
        self.record(expect=409)
        self.change("delete")
        self.assertEqual(self.read()["todos"], dict(results=[result], plans=[]))
        self.change("create", spec=self.spec, expect=409)

    def test_rollback_and_invalid_account(self):
        self.change("create", spec=self.spec)
        before = self.read()
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("""CREATE TRIGGER interrupt BEFORE INSERT ON todo_results
                          BEGIN SELECT RAISE(ABORT,'test'); END""")
        self.record(expect=503)
        self.assertEqual(self.read(), before)
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("DROP TRIGGER interrupt")
        self.expense["accountId"] = uid()
        self.record(expect=404)
        self.assertEqual(self.read(), before)
        del self.expense["accountId"]
        self.record()
        self.assertEqual(len(self.read()["entries"]), 1)

    def test_pause_resume_end_and_edit(self):
        self.change("create", spec=self.spec)
        self.change("pause", today="2027-02-01")
        self.change("skip", revision=2, due="2027-01-31")
        self.change("resume", revision=2, today="2027-06-01")
        self.change("complete", revision=3, due="2027-04-30", expect=409)
        self.change("complete", revision=3, due="2027-07-30", expect=409)
        self.change("complete", revision=3, due="2027-07-31")
        self.change("edit", revision=3, spec=dict(self.spec, title="新车位"))
        self.change("end", revision=4, today="2027-08-01")
        self.change("resume", revision=5, today="2027-09-01", expect=409)
        self.change("complete", revision=5, due="2027-10-31", expect=409)
        saved = self.read()
        self.assertEqual([r["title"] for r in saved["todos"]["results"]], ["停车费"] * 2)
        self.assertFalse(saved["entries"])

    def test_amount_and_isolation(self):
        for fields in [dict(minute=1440), dict(unit="other"), dict(advance=True), dict(step=0),
                       dict(end="2026-01-01"), dict(expense=dict(self.expense, amount=False))]:
            self.change("create", spec=dict(self.spec, **fields), expect=400)
        spec = dict(self.spec, start="2028-02-29", unit="year", step=1, end="2030-02-28")
        del spec["expense"]["amount"]
        self.change("create", spec=spec)
        other = self.call("POST", "create", {"name": "丙"})["token"]
        self.assertNotIn("todos", self.call("GET", "workspace", token=other))
        self.change("complete", due="2028-02-29", token=other, expect=409)
        self.change("record", due="2029-02-28", date="2029-03-01", expense=self.expense, expect=400)
        self.change("record", due="2029-02-28", date="2029-03-01", expense=dict(self.expense, amount=12345))
        self.change("skip", due="2031-02-28", expect=409)
        self.change("delete")
        self.assertEqual(self.read()["entries"][0]["amount"], 12345)

    def test_upgrade_v6(self):
        before = self.read()
        with closing(sqlite3.connect(self.app.path)) as db, db:
            remove_v9(db)
            db.execute("DROP TABLE todo_plans")
            db.execute("DROP TABLE todo_results")
            db.execute("PRAGMA user_version=6")
        database.initialize(self.app.path, create=False)
        self.assertEqual(before, self.read())
        self.change("create", spec=self.spec)
        self.assertEqual(self.call("GET", "health"), {"status": "ok"})

    def test_plain_todo_and_departed_member(self):
        guest = self.call("POST", "join", dict(name="家人", code=self.owner["code"]))["token"]
        spec = dict(title="儿童保健", unit="once", step=1, start="2027-04-30")
        self.change("create", spec=spec)
        self.record(token=guest, expect=400)
        before = self.change("complete", due=spec["start"], token=guest)
        self.assertEqual(before["todos"]["results"][0]["author"], "家人")
        self.assertFalse(before["entries"])
        self.call("DELETE", "me", token=guest)
        after = self.call("GET", "workspace", token=self.token, base=before["version"])
        self.assertEqual(after["todos"]["results"][0]["author"], "已退出成员")
        self.change("complete", due=spec["start"], token=guest, expect=401)

    def test_archived_preset_must_be_corrected(self):
        account = dict(id=uid(), name="微信", kind="wechat", opening=100000)
        self.call("POST", "workspace/accounts", account, self.token)
        self.expense["accountId"] = account["id"]
        self.change("create", spec=self.spec)
        self.call("PUT", "workspace/accounts/" + account["id"], dict(account, archived=True), self.token, revision=1)
        self.record(expect=422)
        self.assertFalse(self.read()["todos"]["results"])
        del self.expense["accountId"]
        saved = self.record()
        self.assertIsNone(saved["entries"][0]["accountId"])
        self.assertEqual(saved["todos"]["plans"][0]["spec"]["expense"]["accountId"], account["id"])

    def test_override_does_not_change_template_or_other_periods(self):
        self.change("create", spec=self.spec)
        self.change("record", due="2027-01-31", expense=dict(self.expense, amount=95000), date="2027-02-05")
        self.change("edit", spec=dict(self.spec, expense=dict(self.expense, amount=100000)))
        self.record(expect=409)
        saved = self.change("record", revision=2, due="2027-04-30",
                            expense=dict(self.expense, amount=100000), date="2027-04-20")
        self.assertEqual([item["amount"] for item in saved["entries"]], [100000, 95000])
        self.assertEqual(saved["todos"]["plans"][0]["spec"]["expense"]["amount"], 100000)

    def test_undo_keep_reuse_and_remove(self):
        self.change("create", spec=self.spec)
        saved = self.record()
        entry, = saved["entries"]
        result, = saved["todos"]["results"]
        link = dict(due=result["due"], entryId=entry["id"], entryRevision=1)
        self.change("undo", original=uid(), removeEntry=True, expect=409, **link)
        reopened = self.change("undo", original=result["request"], **link)
        self.assertEqual(reopened["entries"], [entry])
        self.assertFalse(reopened["todos"]["results"])
        self.assertEqual(reopened["todos"]["reopened"][0]["entryId"], entry["id"])
        self.record(expect=409)
        self.change("record", revision=2, due=result["due"], date=result["due"], expense=self.expense, expect=409)
        again = self.change("reuse", revision=2, **link)
        self.assertEqual(again["entries"], [entry])
        current = again["todos"]["results"][0]["request"]
        self.call("PUT", "workspace/entries/" + entry["id"], dict(entry, amount=123), self.token, revision=1)
        self.change("undo", revision=2, original=current, removeEntry=True, expect=409, **link)
        self.assertEqual(self.read()["entries"][0]["amount"], 123)
        link["entryRevision"] = 2
        before = self.read()
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("""CREATE TRIGGER interrupt BEFORE UPDATE ON todo_results
                          BEGIN SELECT RAISE(ABORT,'test'); END""")
        self.change("undo", revision=2, original=current, removeEntry=True, expect=503, **link)
        self.assertEqual(self.read(), before)
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("DROP TRIGGER interrupt")
        undone = self.change("undo", revision=2, original=current, removeEntry=True, **link)
        self.assertFalse(undone["entries"])
        self.assertFalse(undone["todos"]["results"])
        self.assertIsNone(undone["todos"]["reopened"][0]["entryId"])
        self.change("undo", revision=3, original=current, expect=409, **link)

    def test_undo_plain_and_stale_request(self):
        self.change("create", spec=self.spec)
        due = "2027-01-31"
        before = self.change("complete", due=due)
        original = before["todos"]["results"][0]["request"]
        self.change("undo", due=due, original=original)
        self.change("complete", due=due, expect=409)
        self.change("skip", due=due, revision=2)
        self.change("undo", due=due, original=original, revision=2, expect=409)
        self.assertEqual(self.read()["todos"]["results"][0]["action"], "skip")
