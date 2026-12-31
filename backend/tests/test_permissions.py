"""同一账号在多个家庭的不同角色、关联业务、旧客户端及管理权转移。"""

import json
import secrets
from http.client import HTTPConnection
from unittest.mock import patch
from uuid import uuid4

from backend import server
from backend.xiaolu.ledger import excel

from .support import LedgerHTTPTestCase


def uid():
    return str(uuid4())


class PermissionTests(LedgerHTTPTestCase):
    def setUp(self):
        super().setUp()
        login = dict(username="小林", password=secrets.token_hex(12))
        self.token = self.call("POST", "register", login)["token"]
        self.a = "spaces/" + self.call("POST", "spaces/create", dict(name="小林", id=uid()), self.token)["id"] + "/"
        self.host = self.call("POST", "create", dict(name="小林"))
        self.owner = self.host["token"]
        self.member = self.call("POST", "spaces/join", dict(name="小林", code=self.host["code"], id=uid()), self.token)["id"]
        self.b = "spaces/" + self.member + "/"
        self.call("POST", "entries", self.item, self.owner)

    def manage(self, action, **fields):
        revision = self.call("GET", "family", token=self.owner)["profile"]["revision"]
        return self.call("POST", "family/" + action, dict(revision=revision, member=self.member, **fields), self.owner)

    def restrict(self, *permissions, role="member"):
        self.manage("permissions", permissions=permissions, role=role)
        return self.call("GET", self.b + "family", token=self.token)["access"]["version"]

    def test_no_finance_every_path_and_old_invitation(self):
        self.call("POST", self.a + "entries", self.item, self.token)
        previous = self.call("GET", self.b + "workspace", token=self.token, base="full")
        old = self.call("GET", self.b + "family", token=self.token)["access"]["version"]
        version = self.restrict("members", "todos", role="admin")
        for path in ("workspace", "entries", "excel"):
            for access in (None, old, version):
                self.call("GET", self.b + path, token=self.token, expect=403, version=access)
        self.call("GET", self.b + "workspace", token=self.token, base=previous["version"], version=version, expect=403)
        for path in ("entries", "workspace/todos", "workspace/entries", "workspace/movements",
                     "workspace/splits", "workspace/catalog", "workspace/budgets/copy", "workspace/budgets/allocate"):
            self.call("POST", self.b + path, self.item, self.token, 403, version=version)
        for endpoint in ("preview", "import"):
            with patch.object(excel, "load", side_effect=AssertionError) as load:
                conn = HTTPConnection(*self.app.server_address, timeout=5)
                try:
                    conn.request("POST", "/api/" + self.b + "excel/" + endpoint, b"x",
                                 {"Authorization": "Bearer " + self.token, "Content-Type": excel.MIME,
                                  "X-Access-Version": version})
                    self.assertEqual(conn.getresponse().status, 403)
                    load.assert_not_called()
                finally:
                    conn.close()
        self.call("POST", "join", dict(code=self.host["code"], name="小林"), expect=403)
        self.call("GET", self.b + "account/devices", token=self.token, expect=403)
        self.call("GET", "spaces/" + self.member + "/family", token=self.owner, expect=410)
        self.assertEqual(self.call("GET", "entries", token=self.token), [])
        self.assertEqual(self.call("GET", self.a + "entries", token=self.token)[0]["amount"], 2180)
        self.call("DELETE", "members/" + self.member, token=self.owner)
        self.call("GET", self.b + "todos", token=self.token, expect=410, version=version)

    def test_task_only_and_protected_payment(self):
        book = self.call("GET", "workspace", token=self.owner)["books"][0]["id"]
        payment = dict(bookId=book, amount=8999, category="餐饮")
        spec = dict(title="散步", unit="once", step=1, start="2026-03-01")
        private = dict(action="create", id=uid(), spec=dict(spec, title="敏感事项", expense=payment))
        self.call("POST", "workspace/todos", private, self.owner)
        version = self.restrict("todos")
        path = self.b + "todos"
        simple = dict(action="create", id=uid(), spec=spec)
        saved = self.call("POST", path, simple, self.token, version=version)
        self.assertEqual(set(saved), {"todos"})
        self.assertEqual([p["spec"]["title"] for p in saved["todos"]["plans"]], ["散步"])
        self.assertNotIn("8999", json.dumps(saved))
        self.call("POST", path, dict(private, id=uid()), self.token, 403, version=version)
        self.call("POST", path, dict(id=private["id"], action="delete"), self.token, 403, revision=1, version=version)
        complete = dict(id=simple["id"], action="complete", request=uid(), due=spec["start"])
        self.call("POST", path, complete, self.token, revision=1, version=version)
        self.assertEqual(len(self.call("GET", path, token=self.token, version=version)["todos"]["results"]), 1)

    def test_scoped_snapshot_and_budget(self):
        account = dict(id=uid(), opening=123456, name="隐私账户", kind="cash")
        saved = self.call("POST", "workspace/accounts", account, self.owner)
        book = saved["books"][0]["id"]
        row = dict(self.item, id=uid(), bookId=book, accountId=account["id"])
        old = self.call("POST", "workspace/entries", row, self.owner, base="full")
        version = self.restrict("read", "budget")
        data = self.call("GET", self.b + "workspace", token=self.token, base=old["version"], version=version)
        self.assertIsNone(data["entries"][0]["accountId"])
        self.assertEqual(data["accounts"], [])
        self.assertNotIn("123456", json.dumps(data))
        self.call("POST", self.b + "entries", self.item, self.token, 403, version=version)
        budget = dict(id=uid(), bookId=book, amount=1000, period="2026")
        result = self.call("POST", self.b + "workspace/budgets", budget, self.token, version=version)
        self.assertEqual(result["accounts"], [])
        self.assertEqual(result["budgets"][0]["amount"], 1000)
        version = self.restrict("read", "write")
        self.call("DELETE", self.b + "entries/" + row["id"], token=self.token, expect=403, revision=1, version=version)
        self.call("POST", self.b + "workspace/budgets", budget, self.token, 403, version=version)
        self.call("GET", self.b + "excel", token=self.token, expect=403, version=version)

    def test_profile_transfer_and_revoked_management(self):
        self.manage("profile", title="海边的家", avatar="heart.fill")
        info = self.call("GET", "family", token=self.token)
        self.assertEqual(info["links"][-1]["title"], "海边的家")
        self.assertEqual(self.call("GET", "workspace", token=self.owner)["books"][0]["name"], "家庭账本")
        self.manage("transfer")
        profile = self.call("GET", self.b + "family", token=self.token)["profile"]
        self.call("POST", self.b + "family/accept", dict(revision=uid()), self.token, 412)
        self.call("POST", self.b + "family/accept", dict(revision=profile["revision"]), self.token)
        self.call("POST", "recover", dict(recoveryCode=self.host["recoveryCode"]), expect=403)
        self.call("POST", "invite", {}, self.owner, 403)
        self.call("DELETE", "members/" + self.member, token=self.owner, expect=403)
        info = self.call("GET", self.b + "family", token=self.token)
        self.assertTrue(info["owner"])
        self.assertEqual(sum(r["owner"] for r in info["members"]), 1)
        self.assertEqual(self.call("GET", self.b + "entries", token=self.token)[0]["id"], self.item["id"])

    def test_revoke_before_serialized_response_is_sent(self):
        # 真实 HTTP 读取已结束事务，模拟编码大快照时另一设备完成撤权。
        serialize = server.JSONResponse
        completed = []

        def delay(result, **kwargs):
            response = serialize(result, **kwargs)
            if "books" in result and not completed:
                completed.append(True)
                self.restrict("todos")
            return response

        with patch.object(server, "JSONResponse", delay):
            self.call("GET", self.b + "workspace", token=self.token, expect=403)
        self.assertEqual(completed, [True])

    def test_account_catalog_scope_uses_same_normalization_as_write(self):
        version = self.restrict("read", "write")
        before = self.call("GET", "workspace", token=self.owner, base="full")
        self.call("POST", self.b + "workspace/catalog",
                  dict(scope="account ", previous="", path="新账户"), self.token, 403,
                  version=version, base=before["version"])
        self.assertEqual(self.call("GET", "workspace", token=self.owner, base="full"), before)

    def test_manager_is_scoped_and_cannot_promote_or_remove_admin(self):
        guest = self.call("POST", "join", dict(name="普通家人", code=self.host["code"]))
        target = self.call("GET", "family", token=guest["token"])["access"]["id"]
        version = self.restrict("members")
        prefix = self.b + "members/"
        profile = self.call("GET", "family", token=self.owner)["profile"]
        changed = dict(member=target, role="admin", permissions=[], revision=profile["revision"])
        self.call("POST", self.b + "family/permissions", changed, self.token, 403, version=version)
        self.call("DELETE", prefix + self.member, token=self.token, expect=403, version=version)
        self.call("POST", "family/permissions", changed, self.owner)
        self.call("DELETE", prefix + target, token=self.token, expect=403, version=version)
        self.call("POST", "family/permissions", changed, self.owner, 412)
        revision = self.call("GET", "family", token=self.owner)["profile"]["revision"]
        self.call("POST", "family/permissions", dict(changed, revision=revision, role="member"), self.owner)
        result = self.call("DELETE", prefix + target, token=self.token, version=version)
        self.assertEqual(result, {})
        self.call("GET", "family", token=guest["token"], expect=401)
        self.call("GET", self.b + "entries", token=self.token, version=version, expect=403)

    def test_grant_dependencies_invitation_and_transfer_cancellation(self):
        profile = self.call("GET", "family", token=self.owner)["profile"]
        revision = profile["revision"]
        for scopes, status in [(["write"], 422), (["read", "export"], 422),
                               (["import", "read", "write", "assets"], 422),
                               (["members"], 422), (["read", "read"], 400), (["unknown"], 400)]:
            self.call("POST", "invite", dict(permissions=scopes, revision=revision), self.owner, status)
        invite = self.call("POST", "invite", dict(permissions=[], revision=revision), self.owner)
        self.call("POST", "invite", dict(permissions=["read"], revision=revision), self.owner, 412)
        guest = self.call("POST", "join", dict(name="访客", code=invite["code"]))["token"]
        grant = self.call("GET", "family", token=guest)["access"]
        self.assertEqual(grant["permissions"], [])
        self.call("GET", "workspace", token=guest, expect=403, version=grant["version"])
        self.manage("transfer")
        self.manage("cancel")
        revision = self.call("GET", "family", token=self.owner)["profile"]["revision"]
        self.call("POST", self.b + "family/accept", dict(revision=revision), self.token, 403)
        self.assertTrue(self.call("GET", "family", token=self.owner)["owner"])
