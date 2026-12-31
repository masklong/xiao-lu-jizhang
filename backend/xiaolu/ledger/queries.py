"""只投影对外公开的记账字段，保持全量和增量的记录顺序一致。"""

LEGACY_FIELDS = "id,amount,kind,category,date,note,author,revision"

# 仅投影公开字段。流水使用家庭成员列表中的公开标识；退出成员时一并匿名化。
FIELDS = {
    "books": 'id,name,icon,archived,isPrimary AS "primary",revision',
    "accounts": "id,name,kind,opening,included,archived,revision",
    "entries": LEGACY_FIELDS + ",bookId,accountId,author_id AS memberId",
    "movements": "id,kind,accountId,toAccountId,amount,date,note,revision",
    "budgets": "id,bookId,period,category,amount,revision",
}
ORDER = {
    "books": "isPrimary DESC,rowid",
    "entries": "date DESC,rowid DESC",
    "movements": "date DESC,rowid DESC",
    "budgets": "period DESC,category,rowid",
}


def split_rows(db, family, uid=None):
    # 整份快照一次读取全部份额，增量和幂等核对限定单笔。
    sql = "SELECT entryId,category,amount FROM entry_splits WHERE family=?"
    args = (family,)
    if uid is not None:
        sql += " AND entryId=?"
        args += (uid,)
    parts = {}
    for key, category, value in db.execute(sql + " ORDER BY entryId,position", args):
        parts.setdefault(key, []).append(dict(category=category, amount=value))
    return parts


def collection(db, family, resource):
    order = ORDER.get(resource, "rowid")
    rows = db.execute(f"SELECT {FIELDS[resource]} FROM {resource} WHERE family=? ORDER BY {order}", (family,))
    records = [dict(row) for row in rows]
    if resource == "entries":
        parts = split_rows(db, family)
        for record in records:
            if record["id"] in parts:
                record["splits"] = parts[record["id"]]
    if resource in ("books", "accounts"):
        key = "primary" if resource == "books" else "included"
        for record in records:
            record[key] = bool(record[key])
            record["archived"] = bool(record["archived"])
    return records


def record_change(db, family, resource, uid):
    # 编辑记账日不会改变创建顺序。仅下发同日相邻记录的标识，不暴露数据库行号。
    row = db.execute(f"""SELECT {FIELDS[resource]}, (SELECT newer.id FROM {resource} newer
        WHERE newer.family=item.family AND newer.date=item.date AND newer.rowid>item.rowid
        ORDER BY newer.rowid LIMIT 1) AS predecessor
        FROM {resource} item WHERE family=? AND id=?""", (family, uid)).fetchone()
    if not row:
        return {"id": uid, resource: []}
    record = dict(row)
    if resource == "entries":
        parts = split_rows(db, family, uid)
        if uid in parts:
            record["splits"] = parts[uid]
    after = record.pop("predecessor")
    result = {"id": uid, resource: [record]}
    if after:
        result["after"] = after
    return result
