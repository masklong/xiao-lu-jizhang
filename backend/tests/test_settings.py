"""从真实 HTTP 入口验证个人空间切换、共享设置和 Excel 整批恢复。"""

import io
import json
import secrets
import sqlite3
from contextlib import closing
from http.client import HTTPConnection
from uuid import uuid4

from openpyxl import load_workbook

from backend.xiaolu import database
from backend.xiaolu.ledger import excel
from .support import LedgerHTTPTestCase, remove_v9


def uid():
    return str(uuid4())


class SettingsTests(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        self.credentials = dict(username="小安", password=secrets.token_hex(10))
        self.token = self.call("POST", "register", self.credentials)["token"]

    def read(self, prefix="", token=None):
        return self.call("GET", prefix + "workspace", token=token or self.token, base="full")

    def test_family_link_permissions_and_relogin(self):
        self.call("POST", "entries", self.item, self.token)
        create = dict(id=uid(), name="甲")
        owner = self.call("POST", "spaces/create", create, self.token)
        self.assertNotIn("token", owner)
        self.call("POST", "spaces/create", create, self.token, 409)
        home = "spaces/" + owner["id"] + "/"
        self.assertEqual(self.read(home)["entries"], [])
        self.call("POST", home + "entries", dict(self.item, amount=200), self.token)
        other = self.call("POST", "register", dict(self.credentials, username="小乙"))["token"]
        self.call("GET", home + "workspace", token=other, expect=410)
        join = dict(id=uid(), name="乙", code=owner["code"])
        self.call("POST", "spaces/join", dict(join, code="0"*20), other, 403)
        guest = self.call("POST", "spaces/join", join, other)
        path = "spaces/" + guest["id"] + "/"
        self.call("POST", "spaces/join", dict(join, id=uid()), other, 409)
        self.call("POST", path + "invite", {}, other, 403)
        self.assertEqual(self.read(path, other)["entries"][0]["amount"], 200)
        old = self.token
        self.token = self.call("POST", "login", self.credentials)["token"]
        self.assertEqual(self.call("GET", home + "workspace", token=old)["entries"][0]["amount"], 200)
        self.call("DELETE", "session", token=old)
        self.call("GET", home + "workspace", token=old, expect=401)
        links = self.call("GET", "family", token=self.token)["links"]
        self.assertEqual([item["id"] for item in links], [owner["id"]])
        self.assertEqual(self.read()["entries"][0]["amount"], self.item["amount"])
        self.call("DELETE", "me", token=self.token, expect=409)
        self.call("DELETE", home + "members/" + guest["id"], token=self.token)
        self.call("GET", path + "workspace", token=other, expect=410)
        self.assertEqual(self.call("GET", "family", token=other)["links"], [])
        self.call("DELETE", home + "me", token=self.token)
        self.assertEqual(self.read()["entries"][0]["id"], self.item["id"])
        self.call("DELETE", "me", token=self.token)

    def test_upgrade_v4_and_recovery(self):
        with closing(sqlite3.connect(self.app.path)) as db, db:
            remove_v9(db)
            db.execute("DROP TABLE family_links")
            db.execute("DROP TABLE catalog")
            db.execute("PRAGMA user_version=4")
        database.initialize(self.app.path, create=False)
        owner = self.call("POST", "spaces/create", dict(id=uid(), name="甲"), self.token)
        self.call("POST", "recover", dict(recoveryCode=owner["recoveryCode"]))
        self.call("GET", "spaces/" + owner["id"] + "/family", token=self.token, expect=410)
        self.assertEqual(self.call("GET", "family", token=self.token)["links"], [])

    def setting(self, scope, path, previous="", status=200, base=None):
        return self.call("POST", "workspace/catalog", dict(scope=scope, path=path, previous=previous),
                         self.token, status, base=base or self.read()["version"])

    def test_catalog_integrity(self):
        old = self.read()
        self.setting("income", "副业")
        self.setting("expense", "买菜", base=old["version"], status=409)
        self.setting("income", "副业 / 小店", status=400)
        self.setting("income", "副业 / 小店 / 微信", status=400)
        self.setting("expense", "副业 / 小店", status=422)
        self.setting("expense", "副业")
        self.setting("expense", "副业 / 小店")
        self.setting("expense", "", "副业", 422)
        self.setting("expense", "副业 / 兼职", "副业 / 小店")
        self.setting("expense", "", "副业 / 兼职")
        self.setting("income", "", "副业")
        self.setting("account", "微信", status=409)
        self.setting("account", "公交卡")
        account = dict(id=uid(), name="一号卡", kind="custom:公交卡", opening=0)
        self.call("POST", "workspace/accounts", account, self.token)
        self.setting("account", "", "公交卡", 422)
        other = self.call("POST", "create", dict(name="甲"))["token"]
        self.call("POST", "workspace/accounts", account, other, 422)
        self.assertNotIn("catalog", self.read(token=other))

    def transfer(self, path, token, data=None, base=None, status=200):
        headers = {"Authorization": "Bearer " + token, "Content-Type": excel.MIME}
        if base:
            headers["X-Workspace-Version"] = base
        with closing(HTTPConnection(*self.app.server_address, timeout=10)) as client:
            client.request("GET" if data is None else "POST", "/api/" + path, data, headers)
            response = client.getresponse()
            payload = response.read()
            self.assertEqual(response.status, status, payload[:100] if status == 200 else "")
            if data is None and status == 200:
                self.assertEqual(response.getheader("Content-Type"), excel.MIME)
                return payload
            return json.loads(payload)

    def test_upgrade_v7_and_split_existing_expense(self):
        self.call("POST", "entries", self.item, self.token)
        original = self.read()
        # 模拟版本 7，只在测试服务的临时库中移除新表。
        with closing(sqlite3.connect(self.app.path)) as db, db:
            remove_v9(db)
            db.execute("DROP TABLE entry_splits")
            db.execute("PRAGMA user_version=7")
        database.initialize(self.app.path, create=False)
        self.assertEqual(self.read(), original)
        parts = [dict(category="餐饮", amount=1000), dict(category="购物", amount=1180)]
        row = dict(original["entries"][0], splits=parts)
        route = "workspace/splits/" + row["id"]
        self.call("PUT", "workspace/entries/" + row["id"], row, self.token, 400, revision=1)
        result = self.call("PUT", route, row, self.token, revision=1, base=original["version"])
        self.assertEqual(result["entries"], [dict(row, revision=2)])
        self.call("PUT", "entries/" + row["id"], self.item, self.token, 409, revision=2)
        self.assertEqual(self.read()["entries"], result["entries"])

    def test_split_expense_sync_replay_excel_and_removal(self):
        self.setting("expense", "餐饮 / 午餐")
        self.setting("expense", "小鹿用品")
        initial = self.read()
        parts = [dict(category="餐饮 / 午餐", amount=1100), dict(category="小鹿用品", amount=1080)]
        item = dict(self.item, bookId=initial["books"][0]["id"], category=parts[0]["category"], splits=parts)
        route = "workspace/splits"
        target = route + "/" + item["id"]
        result = self.call("POST", route, item, self.token, base=initial["version"])
        self.assertEqual(result["entries"][0]["splits"], parts)
        self.assertEqual(self.call("POST", route, item, self.token, base=result["version"]),
                         dict(base=result["version"], version=result["version"]))
        updated = dict(item, splits=[dict(parts[0], amount=1200), dict(parts[1], amount=980)])
        self.call("POST", route, updated, self.token, 409)
        self.call("PUT", "workspace/entries/" + item["id"], dict(self.item, bookId=item["bookId"]),
                  self.token, 409, revision=1)
        self.setting("expense", "", previous="小鹿用品", status=422)
        self.call("PUT", target, updated, self.token, revision=1)
        self.call("PUT", target, item, self.token, 409, revision=1)
        self.assertEqual(self.read()["entries"][0]["splits"], updated["splits"])

        data = self.transfer("excel", self.token)
        self.assertFalse(any(self.transfer("excel/preview", self.token, data)["counts"].values()))
        other = self.call("POST", "spaces/create", dict(name="共享", id=uid()), self.token)
        path = "spaces/" + other["id"] + "/excel/"
        preview = self.transfer(path + "preview", self.token, data)
        self.assertEqual(preview["counts"]["entries"], 1)
        imported = self.transfer(path + "import", self.token, data, preview["version"])
        self.assertEqual(imported["entries"][0]["splits"], updated["splits"])
        self.call("DELETE", "workspace/entries/" + item["id"], token=self.token, revision=2)
        self.assertEqual(self.read()["entries"], [])
        self.setting("expense", "", previous="小鹿用品")
        self.assertEqual(self.read("spaces/" + other["id"] + "/")["entries"][0]["splits"], updated["splits"])

    def test_split_validation_and_atomicity(self):
        initial = self.read()
        first = dict(category="餐饮", amount=1000)
        other = dict(category="交通", amount=1180)
        item = dict(self.item, bookId=initial["books"][0]["id"], splits=[first, other])
        for invalid in [[], [first], [first, dict(other, category="餐饮")], [first, dict(other, amount=1179)],
                        [first, dict(other, amount=True)], [other, first], [first, None]]:
            self.call("POST", "workspace/splits", dict(item, splits=invalid), self.token, 400)
        self.call("POST", "workspace/splits", dict(item, kind="income"), self.token, 400)
        self.call("POST", "workspace/splits", dict(item, splits=[first, dict(other, category="不存在")]), self.token, 422)
        self.assertEqual(self.read(), initial)
        self.call("POST", "workspace/splits", item, self.token)
        before = self.read()
        with closing(sqlite3.connect(self.app.path)) as db, db:
            db.execute("""CREATE TRIGGER stop_split BEFORE INSERT ON entry_splits WHEN NEW.position=1
                          BEGIN SELECT RAISE(ABORT,'stop'); END""")
        path = "workspace/splits/" + item["id"]
        self.call("PUT", path, dict(item, amount=2300, splits=[first, dict(other, amount=1300)]),
                  self.token, 503, revision=1)
        self.assertEqual(self.read(), before)
        single = self.call("PUT", path, dict(self.item, bookId=item["bookId"]), self.token, revision=1)
        self.assertNotIn("splits", single["entries"][0])

    def test_excel_manual_additions(self):
        def save():
            output = io.BytesIO()
            book.save(output)
            return output.getvalue()

        book = load_workbook(io.BytesIO(self.transfer("excel", self.token)))
        book["资产账户"].append([None, "常用", "支付宝", 0, "是", "否"])
        for _ in range(2):
            book["收支流水"].append([None, "2026-01-01", "支出", 1.23, "餐饮", None, None, "个人账本", "常用"])
        data = save()
        preview = self.transfer("excel/preview", self.token, data)
        self.assertEqual(preview["counts"]["entries"], 2)
        imported = self.transfer("excel/import", self.token, data, preview["version"])
        self.assertEqual([row["amount"] for row in imported["entries"]], [123, 123])
        self.assertEqual(imported["entries"][0]["accountId"], imported["accounts"][0]["id"])
        self.assertFalse(any(self.transfer("excel/preview", self.token, data)["counts"].values()))
        book["收支流水"]["D2"] = "=1+1"
        self.transfer("excel/preview", self.token, save(), status=400)
        book["收支流水"]["D2"] = 0.001
        self.transfer("excel/preview", self.token, save(), status=400)
        self.assertEqual(imported, self.read())

    def test_excel_roundtrip_and_rollback(self):
        self.setting("expense", "餐饮 / 早餐")
        self.setting("account", "零钱")
        source = self.read()["books"][0]
        second = dict(id=uid(), name="旅行", icon="airplane")
        self.call("POST", "workspace/books", second, self.token)
        accounts = [dict(id=uid(), name=kind, kind=kind, opening=-1234) for kind in ("wechat", "alipay", "custom:零钱")]
        for account in accounts:
            self.call("POST", "workspace/accounts", account, self.token)
        entry = dict(self.item, category="餐饮 / 早餐", note="=1+1", amount=999999999999,
                     accountId=accounts[0]["id"], bookId=second["id"])
        self.call("POST", "workspace/entries", entry, self.token)
        budget = dict(id=uid(), bookId=source["id"], period="2026", amount=1, category="")
        self.call("POST", "workspace/budgets", budget, self.token)
        movement = dict(id=uid(), date="2026-02-28", kind="transfer", amount=123,
                        accountId=accounts[0]["id"], toAccountId=accounts[1]["id"])
        self.call("POST", "workspace/movements", movement, self.token)
        self.call("POST", "workspace/movements", dict(id=uid(), date=movement["date"], kind="adjustment",
                  amount=-234, accountId=accounts[1]["id"], expectedBalance=-1111), self.token)
        self.call("PUT", "workspace/books/" + second["id"], dict(second, archived=True), self.token, revision=1)
        original = self.read()
        target = self.call("POST", "spaces/create", dict(name="家人", id=uid()), self.token)
        prefix = "spaces/" + target["id"] + "/"
        path = prefix + "excel/"
        before = self.read(prefix)
        self.transfer("excel", "", status=401)
        data = self.transfer("excel", self.token)
        book = load_workbook(io.BytesIO(data))
        self.assertEqual(book["收支流水"]["F2"].data_type, "s")
        self.assertEqual(book["收支流水"]["F2"].value, "=1+1")
        self.assertEqual(book["资产账户"]["C2"].value, "微信")
        self.assertEqual(book["资产账户"]["D2"].value, -12.34)
        preview = self.transfer(path + "preview", self.token, data)
        self.assertEqual(preview["counts"]["movements"], 2)
        self.assertEqual(before, self.read(prefix))
        self.transfer(path + "import", self.token, data, uid(), 412)
        self.transfer(path + "preview", self.token, b"bad", status=400)
        # 在预算写入失败时，前面已插入的账户、流水以及版本必须一起回滚。
        book["预算"]["D2"] = -1
        damaged = io.BytesIO()
        book.save(damaged)
        self.transfer(path + "import", self.token, damaged.getvalue(), preview["version"], 400)
        self.assertEqual(before, self.read(prefix))
        after = self.transfer(path + "import", self.token, data, preview["version"])
        self.assertEqual(after, self.read(prefix))
        importer = self.call("GET", prefix + "family", token=self.token)["members"][0]["id"]
        self.assertEqual(after["entries"], [dict(original["entries"][0], author="家人", memberId=importer)])
        self.assertEqual(after["budgets"], [dict(original["budgets"][0], bookId=before["books"][0]["id"])])
        for key in ("accounts", "movements", "catalog"):
            self.assertEqual(after[key], original[key])
        self.assertTrue(after["books"][1]["archived"])
        repeated = self.transfer(path + "preview", self.token, data)
        self.assertFalse(any(repeated["counts"].values()))
        self.assertEqual(self.read(), original)

    def test_expense_leaf_rule_and_old_entries(self):
        old = self.call("POST", "entries", self.item, self.token)
        self.setting("expense", "餐饮 / 早餐")
        # 原请求可核对，改备注也可保留旧一级，复制为新流水则必须细分。
        self.assertEqual(self.call("POST", "entries", self.item, self.token), old)
        updated = self.call("PUT", "entries/" + old["id"], dict(self.item, note="旧账"), self.token, revision=1)
        self.assertEqual(updated["category"], "餐饮")
        for category in ("餐饮", "餐饮 / 晚餐", "餐饮/早餐", "餐饮 / 早餐 / 牛奶"):
            self.call("POST", "entries", dict(self.item, id=uid(), category=category), self.token, 422)
        self.call("POST", "entries", dict(self.item, id=uid(), kind="income", category="工资 / 绩效"), self.token, 422)
        self.call("POST", "entries", dict(self.item, id=uid(), category="餐饮 / 早餐"), self.token)
        self.setting("expense", "", "餐饮 / 早餐", 422)
        self.assertEqual(len(self.read()["entries"]), 2)
        target = self.call("POST", "create", dict(name="家长"))["token"]
        data = self.transfer("excel", self.token)
        version = self.transfer("excel/preview", target, data)["version"]
        restored = self.transfer("excel/import", target, data, version)
        self.assertEqual([row["category"] for row in restored["entries"]], ["餐饮 / 早餐", "餐饮"])
        book = load_workbook(io.BytesIO(data))
        book["收支流水"].append([None, "2026-01-02", "支出", 1, "餐饮", "", "", "个人账本"])
        invalid = io.BytesIO()
        book.save(invalid)
        self.transfer("excel/preview", target, invalid.getvalue(), status=422)
        self.assertEqual(restored, self.read(token=target))

    def test_budget_parent_and_child_validation(self):
        self.setting("expense", "餐饮 / 早餐")
        book = self.read()["books"][0]["id"]
        for name in ("餐饮", "餐饮 / 早餐", "餐饮 / 晚餐"):
            budget = dict(id=uid(), category=name, bookId=book, period="2026-01", amount=500)
            self.call("POST", "workspace/budgets", budget, self.token, 422 if name == "餐饮 / 晚餐" else 200)
        self.assertEqual(len(self.read()["budgets"]), 2)
        self.setting("expense", "", "餐饮 / 早餐", 422)

    def test_allocate_nested_budget(self):
        self.setting("expense", "餐饮 / 早餐")
        self.setting("expense", "餐饮 / 午餐")
        book = self.read()["books"][0]["id"]
        target = dict(bookId=book, period="2026-01")
        self.call("POST", "workspace/budgets", dict(target, id=uid(), amount=1000), self.token)

        def allocate(changes, status=200):
            items = [dict(category=name, amount=value) for name, value in changes.items()]
            return self.call("POST", "workspace/budgets/allocate", dict(target, changes=items),
                             self.token, status, base=self.read()["version"])

        limits = {"餐饮": 700, "餐饮 / 早餐": 200, "餐饮 / 午餐": 500, "交通": 300}
        result = allocate(limits)
        self.assertEqual({row["category"]: row["amount"] for row in result["budgets"]}, {"": 1000, **limits})
        before = self.read()
        allocate({"餐饮 / 早餐": 201, "交通": 299}, 422)
        self.assertEqual(self.read(), before)
        allocate({"餐饮": 0, "交通": 301}, 422)
        self.assertEqual(self.read(), before)
        self.assertEqual(len(allocate({"餐饮": 0})["budgets"]), 4)

    def test_upgrade_income_and_legacy_excel(self):
        self.setting("income", "副业")
        self.setting("income", "副业 · 小店")
        old = dict(self.item, category="副业", kind="income")
        self.call("POST", "entries", old, self.token)
        version = self.read()["version"]
        with closing(sqlite3.connect(self.app.path)) as db, db:
            remove_v9(db)
            db.execute("ALTER TABLE catalog DROP COLUMN icon")
            db.execute("""INSERT INTO catalog(family,scope,path)
                          SELECT space,'income','副业 / 小店' FROM identities""")
            db.execute("UPDATE entries SET category='副业 / 小店'")
            db.execute("PRAGMA user_version=5")
        database.initialize(self.app.path, create=False)
        fresh = self.read()
        self.assertNotEqual(fresh["version"], version)
        self.assertEqual(fresh["entries"][0]["category"], "副业 · 小店 (2)")
        self.assertEqual(fresh["entries"][0]["revision"], 2)
        self.assertEqual(fresh["entries"][0]["amount"], old["amount"])
        self.assertEqual(fresh["catalog"][-1]["path"], "副业 · 小店 (2)")
        book = load_workbook(io.BytesIO(self.transfer("excel", self.token)))
        book["自定义设置"].delete_cols(3)
        book["自定义设置"]["B4"] = "副业 / 小店"
        book["收支流水"].delete_cols(10)
        book["收支流水"]["E2"] = "副业 / 小店"
        legacy = io.BytesIO()
        book.save(legacy)
        self.assertFalse(any(self.transfer("excel/preview", self.token, legacy.getvalue())["counts"].values()))

    def test_catalog_artwork_validation_and_sync(self):
        import base64
        from PIL import Image

        def icon(name, scope, artwork, status=200):
            return self.call("POST", "workspace/catalog", dict(previous=name, path=name, scope=scope, icon=artwork),
                             self.token, status, base=self.read()["version"])

        out = io.BytesIO()
        Image.new("RGB", (96, 96), "teal").save(out, "JPEG")
        jpeg = "jpeg:" + base64.b64encode(out.getvalue()).decode()
        self.setting("expense", "餐饮 / 早餐")
        self.call("POST", "entries", dict(self.item, category="餐饮 / 早餐"), self.token)
        icon("餐饮 / 早餐", "expense", jpeg)
        icon("微信", "account", "star.fill")
        icon("其他", "income", "heart.fill")
        before = self.read()
        self.assertEqual(before["catalogIcons"]["expense"]["餐饮 / 早餐"], jpeg)
        self.assertEqual(before["entries"][0]["revision"], 1)
        for invalid in ("jpeg:invalid", "jpeg:YWJj", "../file", "https://example.test/icon", 1):
            icon("微信", "account", invalid, 400)
        self.assertEqual(self.read(), before)
        target = self.call("POST", "create", dict(name="甲"))["token"]
        self.assertNotIn("catalogIcons", self.read(token=target))
        data = self.transfer("excel", self.token)
        version = self.transfer("excel/preview", target, data)["version"]
        restored = self.transfer("excel/import", target, data, version)
        self.assertEqual(restored["catalogIcons"], before["catalogIcons"])
        self.assertNotIn("account", icon("微信", "account", "")["catalogIcons"])
