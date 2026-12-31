"""账本资源的写入、关联约束及冲突校验，所有金额以分为单位。"""

import datetime
import re
import unicodedata

from . import catalog
from .queries import split_rows
from ..changes import changed, record_deletion
from ..spaces.identity import Member
from ..validation import Failure, field, flag, identifier


MAX_AMOUNT = 999_999_999_999


def amount(body, key="amount", *, signed=False):
    value = body.get(key)
    if type(value) is not int or abs(value) > MAX_AMOUNT or (not signed and value <= 0):
        raise Failure(400, "请检查金额")
    return value


def period(body, key="period"):
    value = field(body, key, 7)
    if not re.fullmatch(r"[0-9]{4}(-(0[1-9]|1[0-2]))?", value) or value.startswith("0000"):
        raise Failure(400, "请检查预算周期")
    return value


def label(body, key, *, required=True):
    # Swift 字符串按规范等价比较；数据库也要把同名的组合字符视为同一项。
    value = unicodedata.normalize("NFC", field(body, key, 32, required=required))
    if len(value) > 32:
        raise Failure(400, "名称过长")
    return value


def parse_values(resource, body):
    # 返回可写字段白名单。作者、主账本标记和修订号只由服务端维护。
    if resource == "books":
        icon = field(body, "icon", 64)
        if not re.fullmatch(r"[A-Za-z0-9._-]+", icon):
            raise Failure(400, "请检查账本图标")
        return dict(name=label(body, "name"), icon=icon, archived=flag(body, "archived", False))

    if resource == "accounts":
        kind = body.get("kind")
        if not isinstance(kind, str) or (kind not in catalog.KINDS and not kind.startswith("custom:")):
            raise Failure(400, "请检查账户类型")
        return dict(name=label(body, "name"), kind=kind, opening=amount(body, "opening", signed=True),
                    included=flag(body, "included", True), archived=flag(body, "archived", False))

    if resource == "budgets":
        return dict(bookId=identifier(body, "bookId"), period=period(body),
                    category=label(body, "category", required=False), amount=amount(body))

    date = field(body, "date", 10)
    if datetime.date.fromisoformat(date).isoformat() != date:
        raise Failure(400, "请检查记账日期")
    note, kind = field(body, "note", 500, False), body.get("kind")
    if resource == "entries":
        if kind not in ("expense", "income"):
            raise Failure(400, "请检查收支类型")
        return dict(kind=kind, amount=amount(body), category=label(body, "category"),
                    date=date, note=note, bookId=identifier(body, "bookId"),
                    accountId=identifier(body, "accountId", optional=True))

    source = identifier(body, "accountId")
    target = identifier(body, "toAccountId", optional=True)
    value = amount(body, signed=kind == "adjustment")
    expected = None
    if kind == "transfer":
        if not target or source == target:
            raise Failure(400, "请选择不同的转出和转入账户")
        if "expectedBalance" in body:
            expected = body["expectedBalance"]
            if type(expected) is not int or not -(2**63) <= expected < 2**63:
                raise Failure(400, "请检查转入账户的原余额")
    elif kind != "adjustment" or target or value == 0:
        raise Failure(400, "请检查账户变动类型和金额")
    else:
        expected = body.get("expectedBalance")
        if type(expected) is not int or not -(2**63) <= expected < 2**63:
            raise Failure(400, "请提供调账前的余额")
    return dict(kind=kind, amount=value, accountId=source, toAccountId=target, date=date,
                note=note, expectedBalance=expected)


def active(db, family, resource, uid):
    row = db.execute(f"SELECT archived FROM {resource} WHERE family=? AND id=?", (family, uid)).fetchone()
    if not row:
        raise Failure(404, "找不到关联的账本或账户")
    if row["archived"]:
        raise Failure(422, "请先恢复已归档的账本或账户")


def balance(db, family, uid):
    # 所有账本共用一个账户。逐笔按分求和，避免 SQLite SUM 的整数上限。
    changes = db.execute("""
        SELECT opening FROM accounts WHERE family=:family AND id=:uid
        UNION ALL
        SELECT CASE WHEN kind='income' THEN amount ELSE -amount END
        FROM entries WHERE family=:family AND accountId=:uid
        UNION ALL
        SELECT CASE WHEN kind='adjustment' THEN amount ELSE -amount END
        FROM movements WHERE family=:family AND accountId=:uid
        UNION ALL
        SELECT amount FROM movements WHERE family=:family AND toAccountId=:uid
    """, {"family": family, "uid": uid})
    return sum(row[0] for row in changes)


def check_values(db, family, resource, uid, values, current):
    # 未改变的关联可以保留，即使原账本或账户已经归档。
    for key, parent in (("bookId", "books"), ("accountId", "accounts"), ("toAccountId", "accounts")):
        if values.get(key) and (not current or values[key] != current[key]):
            active(db, family, parent, values[key])
    if resource in ("books", "accounts"):
        duplicate = db.execute(f"SELECT 1 FROM {resource} WHERE family=? AND name=? AND id<>?",
                               (family, values["name"], uid))
        if duplicate.fetchone():
            raise Failure(409, "已存在同名记录，请同时检查已归档的项目")
    if resource == "books" and current and current["isPrimary"] and values["archived"]:
        raise Failure(422, "默认账本不能归档")
    if resource == "accounts" and values["kind"].startswith("custom:"):
        name = values["kind"][7:]
        if name in catalog.DEFAULTS["account"] or not catalog.contains(db, family, "account", name):
            raise Failure(422, "账户类型不可用")
    if resource == "accounts" and current:
        if current["kind"] != values["kind"] or current["opening"] != values["opening"]:
            raise Failure(422, "账户类型与期初金额不可修改，请用余额调整记录变化")
    if resource == "movements" and values["expectedBalance"] is not None:
        # 还款核对转入账户，调账核对自身。相同标识的成功重放已在进入这里前返回。
        account = values["toAccountId"] or values["accountId"]
        if balance(db, family, account) != values["expectedBalance"]:
            raise Failure(409, "账户余额已有变化，请按最新余额核对")
    if resource == "budgets":
        # 一级限额可独立设定。新增二级预算须指向当前空间已有的子分类。
        path = values["category"]
        if "/" in path and (not current or current["category"] != path):
            if not catalog.contains(db, family, "expense", path):
                raise Failure(422, "请选择已有二级分类")
        same = db.execute("""SELECT 1 FROM budgets WHERE family=? AND bookId=?
                             AND period=? AND category=? AND id<>?""",
                          (family, values["bookId"], values["period"], values["category"], uid))
        if same.fetchone():
            raise Failure(409, "本周期已有这项预算")


def delete(db, family, resource, current):
    uid = current["id"]
    if resource == "books":
        if current["isPrimary"]:
            raise Failure(422, "默认账本不能删除")
        used = db.execute("""SELECT 1 FROM entries WHERE family=? AND bookId=?
                             UNION ALL SELECT 1 FROM budgets WHERE family=? AND bookId=? LIMIT 1""",
                          (family, uid, family, uid))
        if used.fetchone():
            raise Failure(422, "请先移除相关流水和预算，或归档账本")
    if resource == "accounts":
        used = db.execute("""SELECT 1 FROM entries WHERE family=? AND accountId=?
                             UNION ALL SELECT 1 FROM movements WHERE family=? AND accountId=?
                             UNION ALL SELECT 1 FROM movements WHERE family=? AND toAccountId=? LIMIT 1""",
                          (family, uid, family, uid, family, uid))
        if used.fetchone():
            raise Failure(422, "请先移除相关流水和变动，或归档账户")

    record_deletion(db, family, resource, uid)


def parse_splits(body, values):
    if "splits" not in body:
        return []
    rows = body["splits"]
    if values["kind"] != "expense" or not isinstance(rows, list) or not 2 <= len(rows) <= 32:
        raise Failure(400, "仅支出可拆分，请选择 2 至 32 个分类")
    parts = []
    for row in rows:
        if not isinstance(row, dict) or set(row) != {"category", "amount"}:
            raise Failure(400, "请检查拆分明细")
        parts.append(dict(category=label(row, "category"), amount=amount(row)))
    if parts[0]["category"] != values["category"] or len({p["category"] for p in parts}) != len(parts):
        raise Failure(400, "请核对拆分分类，不能重复")
    if sum(p["amount"] for p in parts) != values["amount"]:
        raise Failure(400, "拆分合计必须等于支出总额")
    return parts


def write(db, member: Member, method, resource, uid, body, if_match, legacy_book=None, *, historical=False, split_edit=False):
    family = member.family
    current = db.execute(f"SELECT * FROM {resource} WHERE family=? AND id=?", (family, uid)).fetchone()
    if method != "POST":
        if not current or (legacy_book and current["bookId"] != legacy_book):
            raise Failure(404, "记录不存在")
        if if_match is None:
            raise Failure(428, "请先获取最新版本")
        if if_match != f'"{current["revision"]}"':
            raise Failure(409, "记录已被其他成员更新，请刷新后再试")
        if method == "DELETE":
            delete(db, family, resource, current)
            changed(db, family, resource, uid)
            return
        if identifier(body, "id") != uid:
            raise Failure(400, "记录标识不一致")

    if legacy_book:
        # 旧客户端看不到资产账户字段。不能清空或越过旧接口修改原关联。
        body = dict(body, bookId=legacy_book, accountId=current["accountId"] if current else None)
    values = parse_values(resource, body)
    parts, old_parts = [], []
    if resource == "entries":
        parts = parse_splits(body, values)
        if current:
            old_parts = split_rows(db, family, uid).get(uid, [])
        if old_parts and not parts and not split_edit:
            raise Failure(409, "这笔记录已拆分，请使用新版客户端编辑")
    if resource == "books":
        primary = bool(current and current["isPrimary"])
        if flag(body, "primary", primary) != primary:
            raise Failure(422, "不能切换默认账本")

    if method == "POST":
        if current:
            # 相同成员、相同标识和内容的请求才允许重放。不重置修订或生成新记录。
            if current["author_id"] == member.id and old_parts == parts and all(current[k] == v for k, v in values.items()):
                return
            raise Failure(409, "记录已存在，请刷新")
        # UUID 不因大小写而变成新记录。更新、删除仍精确匹配，兼容历史库中的独立标识。
        if db.execute(f"SELECT 1 FROM {resource} WHERE family=? AND id=? COLLATE NOCASE",
                      (family, uid)).fetchone():
            raise Failure(409, "记录标识大小写不一致，请刷新")
        if db.execute("SELECT 1 FROM deleted_resources WHERE family=? AND resource=? AND id=? COLLATE NOCASE",
                      (family, resource, uid)).fetchone():
            raise Failure(409, "记录已删除，请刷新")

    if resource == "entries":
        if parts:
            # 新增份额只允许当前可用分类，历史直接记在父级的份额仍可编辑。
            existing = {row["category"] for row in old_parts}
            for part in parts:
                path = part["category"]
                if not catalog.contains(db, family, "expense", path):
                    raise Failure(422, "拆分分类已失效，请重新选择")
                catalog.check_entry(db, family, dict(kind="expense", category=path), None,
                                    historical or path in existing)
        else:
            catalog.check_entry(db, family, values, current, historical)
    check_values(db, family, resource, uid, values, current)
    if method == "POST":
        if resource == "entries":
            values["author"] = member.name
        values.update(family=family, id=uid, author_id=member.id)
        columns = ",".join(values)
        placeholders = ",".join("?" for _ in values)
        db.execute(f"INSERT INTO {resource} ({columns}) VALUES ({placeholders})", tuple(values.values()))
    else:
        assignments = ",".join(f"{key}=?" for key in values)
        db.execute(f"UPDATE {resource} SET {assignments},revision=revision+1 WHERE family=? AND id=?",
                   (*values.values(), family, uid))
    if parts != old_parts:
        db.execute("DELETE FROM entry_splits WHERE family=? AND entryId=?", (family, uid))
        db.executemany("INSERT INTO entry_splits(family,entryId,position,category,amount) VALUES (?,?,?,?,?)",
                       [(family, uid, index, part["category"], part["amount"]) for index, part in enumerate(parts)])
    changed(db, family, resource, uid)
