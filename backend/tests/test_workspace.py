"""使用临时数据库，通过实际 HTTP 服务核对家庭快照及跨表约束。"""

import secrets
import sqlite3
import threading
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from unittest.mock import patch
from uuid import UUID, uuid4

from backend.xiaolu import database
from backend.xiaolu.ledger import schema
from backend.xiaolu.spaces import identity
from .support import LedgerHTTPTestCase


def uid():
    return str(uuid4())


class WorkspaceTest(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        self.auth = self.call("POST", "create", {"name": "甲"})
        self.token = self.auth["token"]
        self.primary = self.read()["books"][0]
        self.book = dict(id=uid(), name="旅行", icon="airplane", archived=False, primary=False)
        self.account = dict(id=uid(), name="现金", kind="cash", opening=3500, included=True, archived=False)
        self.budget = dict(id=uid(), bookId=self.primary["id"], period="2025-12", category="", amount=20000)

    def read(self, token=None, base=None):
        return self.call("GET", "workspace", token=token or self.token, base=base)

    def add(self, collection, data, expect=200, token=None):
        return self.call("POST", "workspace/" + collection, data, token or self.token, expect)

    def edit(self, collection, data, expect=200, token=None):
        return self.call("PUT", "workspace/" + collection + "/" + data["id"],
                         data, token or self.token, expect, data.get("revision"))

    def remove(self, collection, data, expect=200, token=None):
        return self.call("DELETE", "workspace/" + collection + "/" + data["id"],
                         None, token or self.token, expect, data.get("revision"))

    def join(self):
        return self.call("POST", "join", {"name": "乙", "code": self.auth["code"]})["token"]

    def test_sync_legacy_writes_and_same_day_order(self):
        full = self.read(base="full")
        version = full["version"]
        self.assertEqual(str(UUID(version)), version)
        self.assertEqual(full, dict(self.read(), version=version))
        self.assertEqual(self.read(base=version), dict(base=version, version=version))
        self.assertEqual(self.read(base="unsupported"), full)

        # 旧版写入也必须可增量读取，标识沿用旧库大小写。
        saved = self.call("POST", "entries", self.item, self.token)
        member = self.call("GET", "family", token=self.token)["members"][0]["id"]
        first = self.read(base=version)
        self.assertNotEqual(first["version"], version)
        self.assertEqual(first, dict(base=version, version=first["version"], id=saved["id"],
                                     entries=[dict(saved, bookId=self.primary["id"], accountId=None, memberId=member)]))
        self.call("POST", "entries", self.item, self.token)
        self.assertEqual(self.read(base=version), first)
        later = dict(self.item, id=uid(), date="2026-03-01", bookId=self.primary["id"])
        other = self.call("POST", "workspace/entries", later, self.token, base=first["version"])
        self.assertNotIn("after", other)
        self.assertEqual(self.read(base=version), dict(self.read(), version=other["version"]))

        # 原流水移到另一日，排序依据仍是最初创建的行号。
        moved = dict(self.item, bookId=self.primary["id"], date=later["date"])
        path = "workspace/entries/" + moved["id"]
        delta = self.call("PUT", path, moved, self.token, revision=1, base=other["version"])
        self.assertEqual(delta["after"], later["id"])
        self.assertEqual(delta["entries"], [dict(moved, revision=2, accountId=None, author="甲", memberId=member)])
        self.assertEqual(self.read()["entries"], other["entries"] + delta["entries"])
        self.call("DELETE", path, token=self.token, revision=1, base=delta["version"], expect=409)
        self.assertEqual(self.read(base=other["version"]), delta)
        removed = self.call("DELETE", path, token=self.token, revision=2, base=delta["version"])
        self.assertEqual(removed, dict(base=delta["version"], version=removed["version"], entries=[], id=moved["id"]))

    def test_sync_collections_and_movement(self):
        version = self.read(base="full")["version"]
        copy = dict(id=uid(), bookId=self.primary["id"], sourcePeriod="2025-12", period="2026-01")
        for path, body in (("books", self.book), ("accounts", self.account), ("budgets", self.budget),
                           ("budgets/copy", copy)):
            delta = self.call("POST", "workspace/" + path, body, self.token, base=version)
            key = path.split("/")[0]
            self.assertEqual(delta, {"base": version, "version": delta["version"], key: self.read()[key]})
            self.assertEqual(self.read(base=version), delta)
            version = delta["version"]
        replay = self.call("POST", "workspace/budgets/copy", copy, self.token, base=version)
        self.assertEqual(replay, dict(base=version, version=version))

        body = dict(id=uid(), kind="adjustment", accountId=self.account["id"], amount=-5,
                    expectedBalance=3500, date="2026-01-02")
        delta = self.call("POST", "workspace/movements", body, self.token, base=version)
        self.assertEqual(delta, dict(base=version, version=delta["version"], id=body["id"],
                                     movements=self.read()["movements"]))
        self.assertNotIn("expectedBalance", delta["movements"][0])
        self.remove("movements", delta["movements"][0])
        self.assertEqual(self.read(base=delta["version"])["movements"], [])

    def test_sync_family_isolation_and_revocation(self):
        guest = self.join()
        outside = self.call("POST", "create", {"name": "外人"})["token"]
        initial = self.read(base="full")["version"]
        self.add("entries", dict(self.item, bookId=self.primary["id"]), token=guest)
        self.assertEqual(self.read(guest, initial), self.read(base=initial))
        self.assertEqual(self.read(outside, initial), self.read(outside, "full"))
        version = self.read(base=initial)["version"]
        self.call("DELETE", "me", token=guest)
        self.call("GET", "workspace", token=guest, base=version, expect=401)
        fresh = self.read(base=version)
        self.assertNotEqual(fresh["version"], version)
        self.assertEqual(fresh, dict(self.read(), version=fresh["version"]))
        self.assertEqual(fresh["entries"][0]["author"], "已退出成员")
        self.assertIsNone(fresh["entries"][0]["memberId"])

    def test_sync_atomic_version_and_stale_write(self):
        initial = self.read(base="full")
        base = initial["version"]
        with closing(sqlite3.connect(self.app.path)) as db:
            db.execute("""CREATE TRIGGER stop_version BEFORE UPDATE OF workspace_version ON families
                          BEGIN SELECT RAISE(ABORT, 'test'); END""")
            self.call("POST", "workspace/accounts", self.account, self.token, expect=503, base=base)
            self.assertEqual(self.read(base="full"), initial)
            db.execute("DROP TRIGGER stop_version")
        # 他人抢先记过一笔，本次写入后必须带回双方结果。
        self.add("books", self.book, token=self.join())
        updated = self.call("POST", "workspace/accounts", self.account, self.token, base=base)
        self.assertEqual(updated, dict(self.read(), version=updated["version"]))
        self.assertEqual(updated["accounts"][0]["id"], self.account["id"])
        self.assertEqual(updated["books"][-1]["id"], self.book["id"])

    def test_lifecycle_and_duplicate_names(self):
        expected = dict(id=self.primary["id"], name="家庭账本", icon="house.fill",
                        archived=False, primary=True, revision=1)
        self.assertEqual(self.read(), dict(books=[expected], entries=[], accounts=[], movements=[], budgets=[]))
        self.assertIs(self.primary["primary"], True)
        self.assertIs(self.primary["archived"], False)
        self.edit("books", dict(self.primary, archived=True), 422)
        self.remove("books", self.primary, 422)
        self.add("books", dict(self.book, primary=True), 422)
        self.edit("books", dict(self.primary, name="大本"))
        guest = self.join()
        for collection, body in (("books", self.book), ("accounts", self.account)):
            added = self.add(collection, body)
            record = added[collection][-1]
            self.assertEqual(record, dict(body, revision=1))
            self.assertIs(record["archived"], False)
            if collection == "accounts":
                self.assertIs(record["included"], True)
                self.edit(collection, dict(record, kind="bank"), 422)
                self.edit(collection, dict(record, opening=0), 422)
            self.assertEqual(self.add(collection, body), added)
            self.add(collection, body, 409, guest)
            self.add(collection, dict(body, name="不同内容"), 409)
            self.remove(collection, body, 428)
            archived = self.edit(collection, dict(record, archived=True), token=guest)[collection][-1]
            self.assertIs(archived["archived"], True)
            self.add(collection, dict(body, id=uid()), 409)
            another = self.add(collection, dict(body, id=uid(), name="备用"))[collection][-1]
            self.edit(collection, dict(another, name=body["name"]), 409)
            self.edit(collection, record, 409)
            restored = self.edit(collection, dict(archived, archived=False))[collection][-2]
            self.assertEqual(restored["revision"], 3)
            self.remove(collection, archived, 409)
            self.remove(collection, restored, token=guest)
            self.add(collection, body, 409)

    def test_legacy_app_preserves_account_and_cannot_access_moved_entries(self):
        self.add("accounts", self.account)
        self.add("books", self.book)
        entry = dict(self.item, bookId=self.primary["id"], accountId=self.account["id"])
        saved = self.add("entries", entry)["entries"][0]
        member = self.call("GET", "family", token=self.token)["members"][0]["id"]
        self.assertEqual(saved, dict(entry, author="甲", revision=1, memberId=member))
        old = self.call("GET", "entries", token=self.token)
        self.assertEqual(old, [dict(self.item, revision=1, author="甲")])
        path = "entries/" + entry["id"]
        self.call("PUT", path, dict(self.item, amount=222), self.token, revision=1)
        saved = self.read()["entries"][0]
        self.assertEqual(saved, dict(entry, author="甲", revision=2, amount=222, memberId=member))
        moved = self.edit("entries", dict(saved, bookId=self.book["id"]))["entries"][0]
        self.assertEqual(moved["revision"], 3)
        self.assertEqual(self.call("GET", "entries", token=self.token), [])
        self.call("PUT", path, self.item, self.token, 404, 3)
        self.call("DELETE", path, None, self.token, 404, 3)
        self.call("POST", "entries", self.item, self.token, 409)
        self.assertEqual(self.read()["entries"], [moved])
        self.remove("books", dict(self.book, revision=1), 422)
        self.remove("accounts", dict(self.account, revision=1), 422)
        self.remove("entries", moved)
        self.call("POST", "entries", self.item, self.token, 409)

    def test_mixed_case_does_not_duplicate_or_restore_uuid(self):
        # 旧客户端可能以大写 UUID 写入，换端交互不能重复计入余额。
        original = dict(self.item, id="FAE107A3-2242-4A2B-BB22-D33F3A663BA1")
        alternate = dict(original, id=original["id"].lower())
        self.call("POST", "entries", original, self.token)
        self.add("entries", dict(alternate, bookId=self.primary["id"]), 409)
        saved, = self.read()["entries"]
        self.assertEqual(saved["id"], original["id"])
        self.remove("entries", saved)
        self.call("POST", "entries", alternate, self.token, 409)
        self.add("entries", dict(alternate, bookId=self.primary["id"]), 409)

        account = self.add("accounts", self.account)["accounts"][0]
        second = self.add("accounts", dict(self.account, name="零钱", id=uid()))["accounts"][1]
        transfer = dict(id=original["id"], accountId=account["id"], toAccountId=second["id"],
                        kind="transfer", amount=10, date="2025-01-01")
        movement, = self.add("movements", transfer)["movements"]
        self.add("movements", dict(transfer, id=alternate["id"]), 409)
        self.assertEqual(self.read()["movements"], [movement])
        self.remove("movements", movement)
        self.add("movements", dict(transfer, id=alternate["id"]), 409)

    def test_archived_allows_existing_associations_only(self):
        book = self.add("books", self.book)["books"][1]
        account = self.add("accounts", self.account)["accounts"][0]
        original = dict(self.item, bookId=book["id"], accountId=account["id"])
        entry = self.add("entries", original)["entries"][0]
        self.edit("books", dict(book, archived=True))
        self.edit("accounts", dict(account, archived=True))
        self.edit("entries", dict(entry, note="修订备注"))
        self.add("entries", dict(original, id=uid(), accountId=None), 422)
        self.add("entries", dict(original, id=uid(), bookId=self.primary["id"]), 422)
        self.add("budgets", dict(self.budget, bookId=book["id"]), 422)
        self.add("movements", dict(id=uid(), kind="adjustment", amount=1, date="2025-01-01",
                                   accountId=account["id"], expectedBalance=1320), 422)
        self.edit("entries", dict(entry, revision=2, bookId=self.primary["id"], accountId=None))
        self.edit("entries", dict(entry, revision=3), 422)

    def test_repayment_checks_destination_after_idempotency(self):
        other = self.join()
        self.add("accounts", self.account)
        card = dict(self.account, id=uid(), name="信用", kind="credit", opening=-1000)
        self.add("accounts", card)
        payment = dict(id=uid(), kind="transfer", accountId=self.account["id"], toAccountId=card["id"],
                       amount=1000, expectedBalance=-1000, date="2026-12-29")
        saved = self.add("movements", payment)
        self.assertEqual(self.add("movements", payment), saved)
        self.assertNotIn("expectedBalance", saved["movements"][0])
        self.add("movements", dict(payment, id=uid()), 409, token=other)
        for bad in (True, None, 2**63):
            self.add("movements", dict(payment, id=uid(), expectedBalance=bad), 400)
        self.assertEqual(self.read()["movements"], saved["movements"])

    def test_copy_requires_same_preview_and_does_not_consume_rejected_request(self):
        source = self.add("budgets", self.budget)["budgets"][0]
        copy = dict(id=uid(), bookId=self.primary["id"], sourcePeriod="2025-12", period="2026-01",
                    expectedAmounts={"": source["amount"]})
        old_version = self.read(base="full")["version"]
        self.edit("budgets", dict(source, amount=30000))
        self.add("budgets/copy", dict(copy, expectedAmounts={"": 30000}, expectedVersion=old_version), 409)
        self.add("budgets/copy", copy, 409)
        self.add("budgets/copy", dict(copy, expectedAmounts={"": True}), 400)
        self.assertEqual(len(self.read()["budgets"]), 1)
        copy["expectedAmounts"] = {"": 30000}
        self.add("entries", dict(self.item, bookId=self.primary["id"]))
        result = self.add("budgets/copy", copy)
        self.assertEqual(self.add("budgets/copy", copy), result)
        self.assertEqual([row["amount"] for row in result["budgets"]], [30000, 30000])

    def test_adjustment_uses_all_books_and_transfer_legs(self):
        self.add("books", self.book)
        account = self.add("accounts", self.account)["accounts"][0]
        credit = self.add("accounts", dict(self.account, id=uid(), name="信用", kind="credit",
                                           opening=-1000, included=False))["accounts"][1]
        self.add("entries", dict(self.item, accountId=account["id"], bookId=self.primary["id"]))
        self.add("entries", dict(self.item, id=uid(), amount=500, kind="income",
                                 accountId=account["id"], bookId=self.book["id"]))
        transfer = dict(id=uid(), accountId=account["id"], toAccountId=credit["id"], kind="transfer",
                        amount=1200, date="2025-06-30", note="还款")
        saved = self.add("movements", transfer)["movements"][0]
        self.assertEqual(saved, dict(transfer, revision=1))
        self.edit("movements", saved, 404)
        self.remove("accounts", credit, 422)
        # 现金为 3500 - 2180 + 500 - 1200 = 620；信用为 -1000 + 1200 = 200。
        adjustment = dict(id=uid(), accountId=account["id"], kind="adjustment",
                          amount=-35, date="2025-06-30", expectedBalance=620)
        self.add("movements", dict(adjustment, expectedBalance=619), 409)
        added = self.add("movements", adjustment)
        self.assertNotIn("expectedBalance", added["movements"][0])
        self.assertEqual(self.add("movements", adjustment), added)
        self.add("movements", dict(adjustment, id=uid()), 409)
        self.add("movements", dict(adjustment, id=uid(), expectedBalance=585))
        self.add("movements", dict(adjustment, id=uid(), accountId=credit["id"], expectedBalance=200))
        self.edit("accounts", dict(credit, archived=True))
        self.remove("movements", saved)
        self.add("movements", transfer, 409)
        self.add("movements", dict(adjustment, id=uid(), expectedBalance=1750))

    def test_concurrent_adjustments_and_budget_copy(self):
        self.add("accounts", self.account)
        self.add("budgets", self.budget)
        guest = self.join()
        for path in ("movements", "budgets/copy"):
            ready = threading.Barrier(2)

            def submit(token):
                if path == "movements":
                    body = dict(id=uid(), accountId=self.account["id"], kind="adjustment",
                                amount=50, date="2025-01-01", expectedBalance=3500)
                else:
                    body = dict(id=uid(), bookId=self.primary["id"], sourcePeriod="2025-12", period="2026-01")
                ready.wait(timeout=3)
                return self.add(path, body, (200, 409), token)

            with ThreadPoolExecutor(2) as pool:
                results = list(pool.map(submit, [self.token, guest]))
            self.assertEqual(sum("error" in result for result in results), 1)
        self.assertEqual(len(self.read()["movements"]), 1)
        self.assertEqual(len(self.read()["budgets"]), 2)

    def test_allocate_budgets(self):
        self.add("budgets", self.budget)
        before = self.read(base="full")

        def allocate(rows, status=200, version=before["version"]):
            changes = [dict(category=k, amount=v) for k, v in rows]
            return self.call("POST", "workspace/budgets/allocate", dict(bookId=self.primary["id"],
                             period="2025-12", changes=changes), self.token, status, base=version)

        allocate([("餐饮", 12000), ("交通", 8001)], 422)
        allocate([("餐饮", 1), ("餐饮", 2)], 400)
        allocate([("购物", True)], 400)
        allocate([("餐饮", 100), ("未设置", 100)], 422)
        self.assertEqual(before, self.read(base="full"))
        result = allocate([("餐饮", 12000), ("交通", 6000)])
        self.assertEqual(result["base"], before["version"])
        allocate([("餐饮", 9000)], 409)
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("""CREATE TRIGGER fail_budget BEFORE INSERT ON budgets WHEN NEW.category='购物'
                          BEGIN SELECT RAISE(ABORT,'stop'); END""")
        allocate([("交通", 0), ("购物", 4000)], 503, result["version"])
        self.assertEqual(self.read(base="full"), dict(before, budgets=result["budgets"], version=result["version"]))
        after = allocate([("交通", 0), ("餐饮", 19000)], 200, result["version"])
        self.assertEqual({row["category"]: (row["amount"], row["revision"]) for row in after["budgets"]},
                         {"": (20000, 1), "餐饮": (19000, 2)})

    def test_budget_copy_rollback_and_uniqueness(self):
        book = self.add("books", self.book)["books"][1]
        total = self.add("budgets", dict(self.budget, bookId=book["id"]))["budgets"][0]
        self.remove("books", book, 422)
        food = self.add("budgets", dict(total, id=uid(), category="餐饮", amount=1500))["budgets"][1]
        self.add("budgets", dict(food, id=uid()), 409)
        self.edit("budgets", dict(food, category=""), 409)
        self.edit("budgets", dict(food, amount=1600))
        self.remove("budgets", food, 409)
        copy = dict(bookId=book["id"], sourcePeriod="2025-12", period="2026-01")
        self.add("budgets/copy", copy, 400)
        self.add("budgets/copy", dict(copy, id="非法标识"), 400)
        copy["id"] = uid()
        self.add("budgets/copy", dict(copy, period="2026"), 400)
        self.add("budgets/copy", dict(copy, period="2026-02"), 400)
        self.add("budgets/copy", dict(copy, sourcePeriod="2024", period="2025"), 404)
        before = self.read()
        with closing(sqlite3.connect(self.app.path)) as db:
            db.execute("""CREATE TRIGGER reject_second BEFORE INSERT ON budgets
                          WHEN NEW.period='2026-01' AND EXISTS (SELECT 1 FROM budgets WHERE period=NEW.period)
                          BEGIN SELECT RAISE(ABORT, 'test'); END""")
            self.add("budgets/copy", copy, 503)
            self.assertEqual(self.read(), before)
            db.execute("DROP TRIGGER reject_second")
        result = self.add("budgets/copy", copy)
        copied = [item for item in result["budgets"] if item["period"] == "2026-01"]
        self.assertEqual([(b["category"], b["amount"], b["revision"]) for b in copied],
                         [("", 20000, 1), ("餐饮", 1600, 1)])
        self.assertEqual(self.add("budgets/copy", copy), result)
        self.add("budgets/copy", dict(copy, id=uid()), 409)
        self.add("budgets", dict(self.budget, id=uid(), bookId=book["id"], period="2025"))
        self.add("budgets/copy", dict(copy, sourcePeriod="2025", period="2026"), 409)
        self.add("budgets/copy", dict(copy, id=uid(), sourcePeriod="2025", period="2026"))
        self.remove("budgets", copied[0])
        self.add("budgets/copy", copy, 409)

    def test_copy_replay_rejects_modified_or_deleted_data(self):
        guest = self.join()
        source, = self.add("budgets", self.budget)["budgets"]
        copy = dict(id=uid(), bookId=self.primary["id"], sourcePeriod="2025-12", period="2026-01")
        ready = threading.Barrier(2)

        def submit(request_id):
            ready.wait(timeout=3)
            return self.add("budgets/copy", dict(copy, id=request_id))

        with ThreadPoolExecutor(2) as pool:
            result, replay = list(pool.map(submit, [copy["id"], copy["id"].upper()]))
        self.assertEqual(result, replay)
        self.assertEqual(len(result["budgets"]), 2)
        target = result["budgets"][0]
        self.assertNotIn("copyId", target)
        self.add("budgets/copy", copy, 409, guest)
        self.edit("budgets", dict(source, amount=25000), token=guest)
        self.add("budgets/copy", copy, 409)
        self.edit("budgets", dict(source, revision=2), token=guest)
        modified = self.edit("budgets", dict(target, amount=26000), token=guest)["budgets"][0]
        self.add("budgets/copy", copy, 409)
        self.remove("budgets", modified, token=guest)
        self.add("budgets/copy", copy, 409)
        self.assertEqual(len(self.read()["budgets"]), 1)
        replacement = self.add("budgets/copy", dict(copy, id=uid()))
        self.add("budgets/copy", copy, 409)
        self.assertEqual(self.read(), replacement)

    def test_cross_family_isolation_and_account_deletion(self):
        other = self.call("POST", "create", {"name": "外人"})["token"]
        guest = self.join()
        book = self.add("books", self.book, token=guest)["books"][1]
        account = self.add("accounts", self.account, token=guest)["accounts"][0]
        entry = dict(self.item, bookId=book["id"], accountId=account["id"])
        movement = dict(id=uid(), accountId=account["id"], kind="adjustment", amount=100,
                        expectedBalance=3500, date="2026-01-01")
        budget = dict(self.budget, bookId=book["id"])
        self.add("movements", movement, token=guest)
        self.add("entries", entry, token=guest)
        self.add("budgets", budget, token=guest)
        copy = dict(id=uid(), bookId=book["id"], sourcePeriod=budget["period"], period="2026-01")
        self.add("budgets/copy", copy, token=guest)
        own, theirs = self.read(), self.read(other)
        self.add("entries", dict(entry, bookId=theirs["books"][0]["id"]), 404, other)
        self.add("entries", dict(entry, accountId=None), 404, other)
        self.add("movements", movement, 404, other)
        self.add("budgets", budget, 404, other)
        for collection in own:
            item = own[collection][-1]
            self.remove(collection, item, 404, other)
            self.edit(collection, item, 404, other)
        self.assertEqual(self.read(), own)
        self.assertEqual(self.read(other), theirs)
        self.call("DELETE", "me", token=guest)
        remaining = self.read()
        self.assertEqual(remaining["entries"][0]["author"], "已退出成员")
        self.assertEqual(remaining["entries"][0]["revision"], 2)
        for key in ("books", "accounts", "movements", "budgets"):
            self.assertEqual(remaining[key], own[key])
        self.call("GET", "workspace", token=guest, expect=401)
        self.add("budgets/copy", copy, 409)
        self.call("DELETE", "me", token=self.token)
        self.assertEqual(self.read(other), theirs)
        with closing(sqlite3.connect(self.app.path)) as db:
            for table in ("members", "books", "accounts", "entries", "movements", "budgets",
                          "budget_copies", "deleted_resources"):
                count = db.execute(f"SELECT count(*) FROM {table} WHERE family=?", (self.auth["code"][:8],))
                self.assertEqual(count.fetchone()[0], 0)
            self.assertFalse(db.execute("PRAGMA foreign_key_check").fetchall())

    def test_validation(self):
        before = self.read()
        for change in [dict(icon="空 白"), dict(name=" "), dict(name="名" * 33), dict(archived=0)]:
            self.add("books", dict(self.book, **change), 400)
        for change in [dict(opening=1.2), dict(opening=True), dict(kind="none"),
                       dict(opening=-(10**12)), dict(included=1)]:
            self.add("accounts", dict(self.account, **change), 400)
        for change in [dict(period="2025-13"), dict(period="0000"), dict(period="2025-1"), dict(amount=0)]:
            self.add("budgets", dict(self.budget, **change), 400)
        movement = dict(id=uid(), accountId=uid(), kind="adjustment", amount=1, date="2026-01-01",
                        expectedBalance=100)
        for change in [dict(amount=0), dict(date="2025-02-29"), dict(note="字" * 501), dict(toAccountId=uid()),
                       dict(kind="transfer"), dict(kind="transfer", toAccountId=movement["accountId"]),
                       dict(kind="transfer", toAccountId=uid(), amount=-1),
                       dict(expectedBalance=True), dict(expectedBalance=2**63), dict(expectedBalance=None)]:
            self.add("movements", dict(movement, **change), 400)
        self.add("entries", self.item, 400)
        self.assertEqual(self.read(), before)

    def test_version_one_upgrade_and_rollback(self):
        # 恢复旧版的已修订流水和已删标识，模拟迁移最后一步中断。
        path = self.app.path + ".v1"
        code = secrets.token_hex(10).upper()
        deleted = dict(self.item, id=uid())
        with closing(database.connect(path, create=True)) as db, db:
            db.executescript(database.BASE_SCHEMA)
            db.execute("INSERT INTO families VALUES (?,?,?)",
                       (code[:8], secrets.token_bytes(16), secrets.token_bytes(64)))
            db.execute("INSERT INTO members VALUES (?,?,?)", (identity.digest(self.token), code[:8], "甲"))
            db.execute("INSERT INTO entries VALUES (?,?,?,?,?,?,?,?)", (code[:8], *self.item.values(), "甲"))
            database.upgrade_members(db)
            # 此处构造已拥有权威作者 ID 的 v1 数据，验证升级后保留同一成员。
            db.execute("UPDATE entries SET revision=3,author_id=(SELECT id FROM members)")
            db.execute("INSERT INTO deleted_entries VALUES (?,?)", (code[:8], deleted["id"]))
            db.execute("PRAGMA user_version=1")
        with patch.object(database, "check_schema", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                database.initialize(path)
        with closing(sqlite3.connect(path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 1)
            self.assertEqual(db.execute("SELECT id,revision FROM entries").fetchall(), [(self.item["id"], 3)])
            self.assertEqual(db.execute("SELECT id FROM deleted_entries").fetchall(), [(deleted["id"],)])
            self.assertIsNone(db.execute("SELECT 1 FROM sqlite_master WHERE name='books'").fetchone())
        database.initialize(path)
        self.app.path = path
        data = self.read()
        self.assertEqual(data["entries"], [dict(self.item, revision=3, author="甲",
                                               memberId=self.call("GET", "family", token=self.token)["members"][0]["id"],
                                               bookId=data["books"][0]["id"], accountId=None)])
        self.call("POST", "entries", deleted, self.token, 409)
        database.initialize(path)
        self.assertEqual(self.read(), data)

    def test_version_two_upgrade_and_restart(self):
        path = self.app.path + ".v2"
        family = self.auth["code"][:8]
        with closing(database.connect(path, create=True)) as db, db:
            db.executescript(database.BASE_SCHEMA)
            db.execute("INSERT INTO families VALUES (?,?,?)", (family, b"salt", b"unused"))
            db.execute("INSERT INTO members VALUES (?,?,?)", (identity.digest(self.token), family, "甲"))
            db.execute("INSERT INTO entries VALUES (?,?,?,?,?,?,?,?)", (family, *self.item.values(), "甲"))
            database.upgrade_members(db)
            schema.upgrade(db)
            db.execute("PRAGMA user_version=2")
        with patch.object(database, "check_schema", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                database.initialize(path)
        with closing(sqlite3.connect(path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 2)
            self.assertNotIn("workspace_version", [r[1] for r in db.execute("PRAGMA table_info(families)")])
        database.initialize(path)
        self.app.path = path
        data = self.read(base="full")
        self.assertEqual(data["entries"][0]["id"], self.item["id"])
        self.assertEqual(str(UUID(data["version"])), data["version"])
        self.add("accounts", self.account)
        change = self.read(base=data["version"])
        database.initialize(path)
        self.assertEqual(self.read(base=data["version"]), change)
        with closing(sqlite3.connect(path)) as db:
            self.assertEqual(db.execute("PRAGMA user_version").fetchone()[0], 9)
            indexes = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='index'")}
            self.assertTrue({"entries_account", "entries_book", "movements_account", "movements_target"} <= indexes)
