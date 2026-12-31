"""预览与确认共用完整的导入路径。预览回滚，确认只接受预览时的空间版本。"""

from . import workspace
from .changes import changed
from .ledger import catalog, records
from .ledger.queries import FIELDS
from .validation import Failure, identifier


def merge(db, member, data, base, preview):
    family = member.family
    before = workspace.snapshot(db, family, "full")
    if not preview and base != before["version"]:
        raise Failure(412, "账本已变化，请重新预览")
    db.execute("SAVEPOINT importing")
    counts = {key: 0 for key in data}
    existing = {(row["scope"], row["path"]): row["icon"] for row in catalog.read(db, family)}
    seen = set()
    for row in data["catalog"]:
        item = row["scope"], row["path"]
        if item in seen:
            raise Failure(400, "重复的设置")
        seen.add(item)
        icon = row.get("icon", "")
        if item in existing:
            if not icon or existing[item] == icon:
                continue
            if existing[item]:
                raise Failure(409, "分类图标冲突")
        if catalog.contains(db, family, *item):
            if not icon:
                continue
            row = dict(row, previous=row["path"])
        catalog.change(db, family, row)
        counts["catalog"] += 1

    primary = [row for row in data["books"] if row["primary"]]
    if len(primary) != 1 or primary[0]["archived"]:
        raise Failure(400, "主账本有误")
    source = primary[0]
    target = next(row for row in before["books"] if row["primary"])
    # 新空间沿用服务端的主账本身份，保留来源的名称与图标。已有账目不改名、不覆盖。
    empty = len(before["books"]) == 1 and not any(before[key] for key in ("entries", "budgets", "accounts"))
    adopt = empty and target["revision"] == 1 and source["id"] != target["id"]
    map_primary = adopt or source["name"] == target["name"]
    if adopt and (source["name"], source["icon"]) != (target["name"], target["icon"]):
        updated = dict(source, id=target["id"])
        records.write(db, member, "PUT", "books", target["id"], updated, '"1"')
        target.update(name=source["name"], icon=source["icon"])
        counts["books"] += 1

    archive = []
    for resource in FIELDS:
        current = {row["id"]: row for row in before[resource]}
        seen = set()
        rows = data[resource]
        if resource in ("entries", "movements"):
            rows = reversed(rows)
        for original in rows:
            row = original.copy()
            historical = row.pop("historical", False)
            uid = identifier(row, "id")
            if resource == "books" and row["primary"] and map_primary:
                uid = row["id"] = target["id"]
            elif resource == "books" and row["primary"] and uid != target["id"]:
                row["primary"] = False
            if map_primary and row.get("bookId") == source["id"]:
                row["bookId"] = target["id"]
            if uid.lower() in seen:
                raise Failure(400, "文件内编号重复")
            seen.add(uid.lower())
            # 同标识仅允许完全相同的业务内容，绝不拿表内原作者冒充当前成员。
            if uid in current:
                if (current[uid].get("splits") != row.get("splits")
                        or any(current[uid].get(k) != v for k, v in row.items() if k != "author")):
                    raise Failure(409, "已有同编号的不同记录")
                continue
            if row.get("archived"):
                archive.append((resource, row.copy()))
                row["archived"] = False
            if resource == "movements" and row["kind"] == "adjustment":
                row["expectedBalance"] = records.balance(db, family, row["accountId"])
            records.write(db, member, "POST", resource, uid, row, None, historical=historical)
            counts[resource] += 1
    # 先恢复历史关联，最后归档本批新增的父记录，不绕过现有归档限制。
    for resource, row in archive:
        records.write(db, member, "PUT", resource, row["id"], row, '"1"')
    if preview:
        db.execute("ROLLBACK TO importing")
    elif any(counts.values()):
        changed(db, family)
    db.execute("RELEASE importing")
    if preview:
        return {"version": before["version"], "counts": counts}
    return workspace.snapshot(db, family, "full")
