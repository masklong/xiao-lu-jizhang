"""现有业务与跨模块操作的授权入口，写响应也按读取范围过滤。"""

import json
import re

from . import todos
from .spaces.access import BUSINESS, require
from .validation import Failure, field, identifier


def check_version(member, version):
    if version and member.version != version:
        raise Failure(403, "成员权限已变化，请重新读取家庭资料")
    if not version and not member.permissions.issuperset(BUSINESS):
        raise Failure(403, "请使用支持家庭权限的新版客户端")


def authorize(db, member, method, path, body, version):
    check_version(member, version)
    if path in ("/api/excel", "/api/excel/preview", "/api/excel/import"):
        require(member, "export" if method == "GET" else "import")
        return
    if path == "/api/todos":
        require(member, "todos")
        if method == "POST":
            check_todo(db, member, body)
        return
    require(member, "read")
    if method == "GET":
        return
    if path == "/api/workspace/todos":
        require(member, "todos")
        check_todo(db, member, body)
        return
    if re.fullmatch(r"/api/workspace/budgets(?:/[^/]+)?", path):
        require(member, "budget")
        return
    require(member, "write")
    if (path.startswith(("/api/workspace/accounts", "/api/workspace/movements"))
            or (path == "/api/workspace/catalog" and field(body, "scope", 8) == "account")):
        require(member, "assets")
    if "assets" not in member.permissions:
        match = re.fullmatch(r"/api/(?:workspace/)?(?:entries|splits)(?:/(.+))?", path)
        if match and (body.get("accountId") is not None or db.execute(
                "SELECT 1 FROM entries WHERE family=? AND id=? AND accountId IS NOT NULL",
                (member.family, match[1])).fetchone()):
            raise Failure(403, "关联账户的账目需要资产权限")


def can_pay(member):
    return member.permissions.issuperset({"write", "assets"})


def check_todo(db, member, body):
    # 缺任一缴费能力时仅可办理从未关联账目的普通计划，包括旧记录撤销。
    if can_pay(member):
        return
    uid = identifier(body, "id").lower()
    spec = body.get("spec")
    if (body.get("action") in ("record", "reuse") or body.get("expense") is not None
            or body.get("entryId") is not None or body.get("removeEntry")
            or isinstance(spec, dict) and spec.get("expense") is not None
            or financial_plan(db, member.family, uid)):
        raise Failure(403, "缴费事项需要记账和资产权限")


def financial_plan(db, family, uid):
    row = db.execute("SELECT spec FROM todo_plans WHERE family=? AND id=?", (family, uid)).fetchone()
    return bool((row and json.loads(row[0]).get("expense")) or db.execute(
        "SELECT 1 FROM todo_results WHERE family=? AND planId=? AND entryId IS NOT NULL", (family, uid)).fetchone())


def visible_todos(member, data):
    if can_pay(member):
        return data
    hidden = {p["id"] for p in data["plans"] if p["spec"].get("expense")}
    for key in ("results", "reopened"):
        hidden.update(row["planId"] for row in data.get(key, []) if row.get("entryId"))
    plans = [p for p in data["plans"] if p["id"] not in hidden]
    allowed = {p["id"] for p in plans}
    return dict(plans=plans, **{k: [r for r in data.get(k, []) if r["planId"] in allowed]
                                for k in ("results", "reopened")})


def tasks(db, member):
    data = todos.snapshot(db, member.family).get("todos", {"plans": [], "results": []})
    return {"todos": visible_todos(member, data)}


def project(member, result):
    if "todos" not in member.permissions:
        result.pop("todos", None)
    elif "todos" in result:
        result["todos"] = visible_todos(member, result["todos"])
    if "assets" not in member.permissions:
        result["accounts"] = []
        result["movements"] = []
        for entry in result["entries"]:
            if entry.get("accountId"):
                entry["locked"] = True
            entry["accountId"] = None
        if "catalog" in result:
            result["catalog"] = [v for v in result["catalog"] if v["scope"] != "account"]
        if "catalogIcons" in result:
            result["catalogIcons"].pop("account", None)
    return result
