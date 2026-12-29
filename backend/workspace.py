"""家庭共享账本、资产、预算和收支。读写均在调用者的单个事务内完成。"""

import datetime
import re
import unicodedata
from uuid import UUID, uuid4

if __package__:
    from .validation import Failure, field
else:
    from validation import Failure, field


MAX_AMOUNT = 999_999_999_999
ACCOUNT_KINDS = ("cash", "bank", "wallet", "investment", "receivable", "credit", "loan", "other")
LEGACY_FIELDS = "id,amount,kind,category,date,note,author,revision"

# 数据库字段仅从这里的白名单投影。内部作者 ID 和家庭索引不能出现在快照中。
FIELDS = {
    "books": 'id,name,icon,archived,isPrimary AS "primary",revision',
    "accounts": "id,name,kind,opening,included,archived,revision",
    "entries": LEGACY_FIELDS + ",bookId,accountId",
    "movements": "id,kind,accountId,toAccountId,amount,date,note,revision",
    "budgets": "id,bookId,period,category,amount,revision",
}
ORDER = {
    "books": "isPrimary DESC,rowid",
    "entries": "date DESC,rowid DESC",
    "movements": "date DESC,rowid DESC",
    "budgets": "period DESC,category,rowid",
}


def changed(db, family, resource=None, uid=None):
    # 只在写入生效时推进版本，和业务数据一起提交或回滚。幂等重试不产生新版本。
    db.execute("""UPDATE families SET workspace_base=workspace_version,workspace_version=?,
                  changed_resource=?,changed_id=? WHERE selector=?""", (str(uuid4()), resource, uid, family))


def collection(db, family, resource):
    order = ORDER.get(resource, "rowid")
    rows = db.execute(f"SELECT {FIELDS[resource]} FROM {resource} WHERE family=? ORDER BY {order}", (family,))
    records = [dict(row) for row in rows]
    if resource in ("books", "accounts"):
        key = "primary" if resource == "books" else "included"
        for record in records:
            record[key] = bool(record[key])
            record["archived"] = bool(record["archived"])
    return records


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
    for key in FIELDS:
        result[key] = collection(db, family, key)
    return result


def record_change(db, family, resource, uid):
    # 编辑记账日不会改变创建顺序。仅下发同日相邻记录的标识，不暴露数据库行号。
    row = db.execute(f"""SELECT {FIELDS[resource]}, (SELECT newer.id FROM {resource} newer
        WHERE newer.family=item.family AND newer.date=item.date AND newer.rowid>item.rowid
        ORDER BY newer.rowid LIMIT 1) AS predecessor
        FROM {resource} item WHERE family=? AND id=?""", (family, uid)).fetchone()
    if not row:
        return {"id": uid, resource: []}
    record = dict(row)
    after = record.pop("predecessor")
    result = {"id": uid, resource: [record]}
    if after:
        result["after"] = after
    return result


def identifier(body, key, *, optional=False):
    if optional and body.get(key) is None:
        return None
    value = field(body, key, 36)
    if str(UUID(value)) != value.lower():
        raise Failure(400, "标识格式错误")
    return value


def flag(body, key, default):
    value = body.get(key, default)
    if type(value) is not bool:
        raise Failure(400, "请检查开关选项")
    return value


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


def label(body, key):
    # Swift 字符串按规范等价比较；数据库也要把同名的组合字符视为同一项。
    value = unicodedata.normalize("NFC", field(body, key, 32, required=key == "name"))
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
        if kind not in ACCOUNT_KINDS:
            raise Failure(400, "请检查账户类型")
        return dict(name=label(body, "name"), kind=kind, opening=amount(body, "opening", signed=True),
                    included=flag(body, "included", True), archived=flag(body, "archived", False))

    if resource == "budgets":
        return dict(bookId=identifier(body, "bookId"), period=period(body),
                    category=label(body, "category"), amount=amount(body))

    date = field(body, "date", 10)
    if datetime.date.fromisoformat(date).isoformat() != date:
        raise Failure(400, "请检查记账日期")
    note, kind = field(body, "note", 500, False), body.get("kind")
    if resource == "entries":
        if kind not in ("expense", "income"):
            raise Failure(400, "请检查收支类型")
        return dict(kind=kind, amount=amount(body), category=field(body, "category", 32),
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
    if resource == "accounts" and current:
        if current["kind"] != values["kind"] or current["opening"] != values["opening"]:
            raise Failure(422, "账户类型与期初金额不可修改，请用余额调整记录变化")
    if resource == "movements" and values["expectedBalance"] is not None:
        # 还款核对转入账户，调账核对自身。相同标识的成功重放已在进入这里前返回。
        account = values["toAccountId"] or values["accountId"]
        if balance(db, family, account) != values["expectedBalance"]:
            raise Failure(409, "账户余额已有变化，请按最新余额核对")
    if resource == "budgets":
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

    db.execute(f"DELETE FROM {resource} WHERE family=? AND id=?", (family, uid))
    db.execute("INSERT INTO deleted_resources VALUES (?,?,?)", (family, resource, uid))


def write(db, member, method, resource, uid, body, if_match, legacy_book=None):
    family = member["family"]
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
    if resource == "books":
        primary = bool(current and current["isPrimary"])
        if flag(body, "primary", primary) != primary:
            raise Failure(422, "不能切换默认账本")

    if method == "POST":
        if current:
            # 相同成员、相同标识和内容的请求才允许重放。不重置修订或生成新记录。
            if current["author_id"] == member["id"] and all(current[k] == v for k, v in values.items()):
                return
            raise Failure(409, "记录已存在，请刷新")
        # UUID 不因大小写而变成新记录。更新、删除仍精确匹配，兼容历史库中的独立标识。
        if db.execute(f"SELECT 1 FROM {resource} WHERE family=? AND id=? COLLATE NOCASE",
                      (family, uid)).fetchone():
            raise Failure(409, "记录标识大小写不一致，请刷新")
        if db.execute("SELECT 1 FROM deleted_resources WHERE family=? AND resource=? AND id=? COLLATE NOCASE",
                      (family, resource, uid)).fetchone():
            raise Failure(409, "记录已删除，请刷新")

    check_values(db, family, resource, uid, values, current)
    if method == "POST":
        if resource == "entries":
            values["author"] = member["name"]
        values.update(family=family, id=uid, author_id=member["id"])
        columns = ",".join(values)
        placeholders = ",".join("?" for _ in values)
        db.execute(f"INSERT INTO {resource} ({columns}) VALUES ({placeholders})", tuple(values.values()))
    else:
        assignments = ",".join(f"{key}=?" for key in values)
        db.execute(f"UPDATE {resource} SET {assignments},revision=revision+1 WHERE family=? AND id=?",
                   (*values.values(), family, uid))
    changed(db, family, resource, uid)


def previous_period(target):
    if len(target) == 4:
        return f"{int(target) - 1:04d}"
    month = datetime.date.fromisoformat(target + "-01")
    if month == datetime.date.min:
        raise Failure(400, "没有更早的预算月份")
    return (month - datetime.timedelta(days=1)).isoformat()[:7]


def copy_budgets(db, member, body):
    family, book = member["family"], identifier(body, "bookId")
    request_id = identifier(body, "id").lower()
    source, target = period(body, "sourcePeriod"), period(body)
    if source != previous_period(target):
        raise Failure(400, "只可从上月或上年复制预算")

    receipt = db.execute("SELECT * FROM budget_copies WHERE family=? AND id=?", (family, request_id)).fetchone()
    items = db.execute("""SELECT category,amount FROM budgets
                          WHERE family=? AND bookId=? AND period=? ORDER BY category""",
                       (family, book, source)).fetchall()
    copied = db.execute("""SELECT category,amount,revision,copyId FROM budgets
                           WHERE family=? AND bookId=? AND period=? ORDER BY category""",
                        (family, book, target)).fetchall()
    if receipt:
        # 原请求只确认已提交的整批结果，绝不重建或覆盖家人已修改的预算。
        if (receipt["author_id"] != member["id"] or receipt["bookId"] != book
                or receipt["sourcePeriod"] != source or receipt["period"] != target
                or not len(items) == len(copied) == receipt["itemCount"]
                or any(row["copyId"] != request_id or row["revision"] != 1 for row in copied)
                or any(tuple(item) != row[:2] for item, row in zip(items, copied))):
            raise Failure(409, "原复制请求或预算已有变化，请刷新核对")
        return

    active(db, family, "books", book)
    if copied:
        raise Failure(409, "目标周期已有预算")
    if not items:
        raise Failure(404, "来源周期没有预算")
    # 只比较用户看到的限额。其他账本、收支或无关周期变化不妨碍复制。
    if "expectedAmounts" in body:
        preview = body["expectedAmounts"]
        if not isinstance(preview, dict) or any(type(value) is not int or not 0 < value <= MAX_AMOUNT
                                                for value in preview.values()):
            raise Failure(400, "请检查来源预算")
        if preview != {row["category"]: row["amount"] for row in items}:
            raise Failure(409, "上期预算已有变化，请重新核对")
    if "expectedVersion" in body:
        version = identifier(body, "expectedVersion").lower()
        current = db.execute("SELECT workspace_version FROM families WHERE selector=?", (family,)).fetchone()[0]
        if version != current:
            raise Failure(409, "来源版本已有变化，请重新核对")
    # 请求标识和所有分类一起提交，写入失败后可用相同标识安全重试。
    db.execute("""INSERT INTO budget_copies (family,id,bookId,sourcePeriod,period,itemCount,author_id)
                  VALUES (?,?,?,?,?,?,?)""", (family, request_id, book, source, target, len(items), member["id"]))
    db.executemany("""INSERT INTO budgets (family,id,bookId,period,category,amount,author_id,copyId)
                      VALUES (?,?,?,?,?,?,?,?)""",
                   [(family, str(uuid4()), book, target, row["category"], row["amount"], member["id"], request_id)
                    for row in items])
    changed(db, family, "budgets")


def route(db, member, method, path, body, if_match, base=None):
    family = member["family"]
    if method == "GET" and path == "/api/workspace":
        return snapshot(db, family, base)
    if method == "POST" and path == "/api/workspace/budgets/copy":
        copy_budgets(db, member, body)
        return snapshot(db, family, base)

    match = re.fullmatch(r"/api/(workspace/)?([a-z]+)(?:/([0-9a-fA-F-]{36}))?", path)
    if not match:
        raise Failure(404, "接口不存在")
    prefix, resource, uid = match.groups()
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
    write(db, member, method, resource, uid, body, if_match, legacy_book)
    if not legacy_book:
        return snapshot(db, family, base)
    if method == "DELETE":
        return {}
    return dict(db.execute(f"SELECT {LEGACY_FIELDS} FROM entries WHERE family=? AND bookId=? AND id=?",
                           (family, legacy_book, uid)).fetchone())
