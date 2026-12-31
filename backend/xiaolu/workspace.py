"""兼容现有账本协议。只在这里组合记账与待办的快照和跨业务操作。"""

import re

from . import todos
from .changes import changed
from .ledger import budgets, catalog, records
from .ledger.queries import FIELDS, LEGACY_FIELDS, collection, record_change
from .spaces.identity import Member
from .validation import Failure, identifier


# 历史接口使用主账本名展示家庭，授权只依赖身份关联。
def linked_families(db, space):
    rows = db.execute("""SELECT m.id,m.name,m.owner,m.family,b.name AS title
        FROM family_links l JOIN members m ON m.id=l.member AND m.family=l.family
        JOIN books b ON b.family=l.family AND b.isPrimary=1
        WHERE l.space=? ORDER BY l.rowid""", (space,))
    return [dict(dict(row), owner=bool(row["owner"])) for row in rows]


def check_deletion_version(db, family, base):
    # 提示和确认之间若有账目变化，保留整个家庭，要求重新核对删除范围。
    version = db.execute("SELECT workspace_version FROM families WHERE selector=?", (family,)).fetchone()[0]
    if base != version:
        raise Failure(412, "账本已变化，请重新确认注销范围")


def member_removed(db, family, uid):
    # 匿名化可能影响多笔流水，其他设备下次同步必须获取全量。
    if db.execute("""UPDATE entries SET author='已退出成员',author_id=NULL,revision=revision+1
                     WHERE family=? AND author_id=?""", (family, uid)).rowcount or db.execute(
            "SELECT 1 FROM todo_results WHERE family=? AND member=?", (family, uid)).fetchone():
        changed(db, family)


def snapshot(db, family, base=None):
    result = {}
    if base is not None:
        version, previous, resource, uid = db.execute("""SELECT workspace_version,workspace_base,
            changed_resource,changed_id FROM families WHERE selector=?""", (family,)).fetchone()
        result["version"] = version
        if base == version:
            return dict(result, base=base)
        if base == previous and resource in FIELDS:
            result["base"] = base
            if resource in ("entries", "movements"):
                result.update(record_change(db, family, resource, uid))
            else:
                result[resource] = collection(db, family, resource)
            return result

    # 未协商版本、首次加载、跨版本或批量匿名化时，仍在原事务内读取全部集合。
    result.update(todos.snapshot(db, family))
    result.update(catalog.snapshot(db, family))
    for key in FIELDS:
        result[key] = collection(db, family, key)
    return result


def route(db, member: Member, method, path, body, if_match, base=None):
    family = member.family
    if method == "GET" and path == "/api/workspace":
        return snapshot(db, family, base)
    if method == "POST" and path == "/api/workspace/todos":
        todos.change(db, member, body, if_match)
        # 完成可能同时改变待办与流水，不能只下发其中一项的增量。
        changed(db, family)
        return snapshot(db, family, base)
    if method == "POST" and path == "/api/workspace/catalog":
        version = db.execute("SELECT workspace_version FROM families WHERE selector=?", (family,)).fetchone()[0]
        if base != version:
            raise Failure(409, "账本已变化，请刷新后重试")
        catalog.change(db, family, body)
        changed(db, family)
        return snapshot(db, family, base)
    if method == "POST" and path == "/api/workspace/budgets/allocate":
        budgets.allocate_budgets(db, member, body, base)
        return snapshot(db, family, base)
    if method == "POST" and path == "/api/workspace/budgets/copy":
        budgets.copy_budgets(db, member, body)
        return snapshot(db, family, base)

    match = re.fullmatch(r"/api/(workspace/)?([a-z]+)(?:/([0-9a-fA-F-]{36}))?", path)
    if not match:
        raise Failure(404, "接口不存在")
    prefix, resource, uid = match.groups()
    # 独立写入口使旧服务拒绝拆分请求，防止忽略新字段后按首项记整笔。
    split_edit = prefix is not None and resource == "splits"
    if split_edit:
        if method not in ("POST", "PUT") or (method == "POST" and "splits" not in body):
            raise Failure(400, "请检查拆分请求")
        resource = "entries"
    elif "splits" in (body or {}):
        raise Failure(400, "请使用拆分记账入口")
    if resource not in FIELDS or (not prefix and resource != "entries"):
        raise Failure(404, "接口不存在")

    legacy_book = None
    if not prefix:
        legacy_book = db.execute("SELECT id FROM books WHERE family=? AND isPrimary=1", (family,)).fetchone()["id"]
        if method == "GET" and not uid:
            return [dict(row) for row in db.execute(
                f"SELECT {LEGACY_FIELDS} FROM entries WHERE family=? AND bookId=? ORDER BY date DESC,rowid DESC",
                (family, legacy_book))]

    if method == "POST" and not uid:
        uid = identifier(body, "id")
    elif not uid or method not in ("PUT", "DELETE") or (resource == "movements" and method == "PUT"):
        raise Failure(404, "接口不存在")
    records.write(db, member, method, resource, uid, body, if_match, legacy_book, split_edit=split_edit)
    if not legacy_book:
        return snapshot(db, family, base)
    if method == "DELETE":
        return {}
    return dict(db.execute(f"SELECT {LEGACY_FIELDS} FROM entries WHERE family=? AND bookId=? AND id=?",
                           (family, legacy_book, uid)).fetchone())
