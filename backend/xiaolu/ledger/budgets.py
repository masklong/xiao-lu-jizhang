"""整批复制和分配预算，复用普通记账的金额、分类和删除约束。"""

import datetime
from uuid import uuid4

from . import catalog
from .records import MAX_AMOUNT, active, amount, delete, label, period
from ..changes import changed
from ..validation import Failure, identifier


def previous_period(target):
    if len(target) == 4:
        return f"{int(target) - 1:04d}"
    month = datetime.date.fromisoformat(target + "-01")
    if month == datetime.date.min:
        raise Failure(400, "没有更早的预算月份")
    return (month - datetime.timedelta(days=1)).isoformat()[:7]


def copy_budgets(db, member, body):
    family, book = member.family, identifier(body, "bookId")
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
        if (receipt["author_id"] != member.id or receipt["bookId"] != book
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
                  VALUES (?,?,?,?,?,?,?)""", (family, request_id, book, source, target, len(items), member.id))
    db.executemany("""INSERT INTO budgets (family,id,bookId,period,category,amount,author_id,copyId)
                      VALUES (?,?,?,?,?,?,?,?)""",
                   [(family, str(uuid4()), book, target, row["category"], row["amount"], member.id, request_id)
                    for row in items])
    changed(db, family, "budgets")


def allocate_budgets(db, member, body, base):
    # 只修改明确列出的限额。总限额和未触及的分类保留原修订号。
    family, book, target = member.family, identifier(body, "bookId"), period(body)
    version = db.execute("SELECT workspace_version FROM families WHERE selector=?", (family,)).fetchone()[0]
    if base != version:
        raise Failure(409, "账本已变化，请刷新后核对预算")
    active(db, family, "books", book)
    current = {r["category"]: r for r in db.execute(
        "SELECT * FROM budgets WHERE family=? AND bookId=? AND period=?", (family, book, target))}
    if "" not in current:
        raise Failure(422, "请先设置总预算")
    changes = body.get("changes")
    if not isinstance(changes, list) or not changes:
        raise Failure(400, "请填写分类预算")
    limits = {key: row["amount"] for key, row in current.items() if key}
    edits = {}
    for change in changes:
        if not isinstance(change, dict) or set(change) != {"category", "amount"}:
            raise Failure(400, "请核对分类预算")
        key = label(change, "category")
        value = amount(change, signed=True)
        if key in edits or value < 0 or (value == 0 and key not in current):
            raise Failure(400, "请核对分配金额与分类")
        if key not in current and not catalog.contains(db, family, "expense", key):
            raise Failure(422, "分类已变化，请重新选择")
        edits[key] = value
        if value:
            limits[key] = value
        else:
            del limits[key]

    # 父级有上限时，子项占用父级额度；无父级时直接占用总额度。
    used, children = 0, {}
    for key, value in limits.items():
        root, separator, _ = key.partition(catalog.SEPARATOR)
        if separator and root in limits:
            children[root] = children.get(root, 0) + value
        else:
            used += value
    if used > current[""]["amount"] or any(value > limits[root] for root, value in children.items()):
        raise Failure(422, "分类分配超出可用额度")

    for key, value in edits.items():
        old = current.get(key)
        if old and old["amount"] == value:
            continue
        if not value:
            delete(db, family, "budgets", old)
        elif old:
            db.execute("UPDATE budgets SET amount=?,revision=revision+1 WHERE family=? AND id=?",
                       (value, family, old["id"]))
        else:
            db.execute("""INSERT INTO budgets (family,id,bookId,period,category,amount,author_id)
                          VALUES (?,?,?,?,?,?,?)""", (family, str(uuid4()), book, target, key, value, member.id))
    changed(db, family, "budgets")
