"""本机单账本主动复制。无服务端试传预览，整批与回执在同一个写事务提交。"""

import hashlib
import json

from .changes import changed
from .ledger import catalog, records
from .spaces.access import require
from .validation import Failure, field, identifier

MAX_BYTES = 8 * 1024 * 1024


def receipt(db, member, uid):
    require(member, "import")
    return db.execute("SELECT digest,result FROM copy_receipts WHERE family=? AND member=? AND id=?",
                      (member.family, member.id, uid)).fetchone()


def lookup(db, member, uid):
    row = receipt(db, member, uid)
    if not row:
        raise Failure(404, "没有此批次")
    return json.loads(row["result"])


def commit(db, member, body, version):
    require(member, "import")
    uid = identifier(body, "id").lower()
    data = json.dumps(body, sort_keys=True, ensure_ascii=False, allow_nan=False).encode()
    digest = hashlib.sha256(data).digest()
    previous = receipt(db, member, uid)
    if previous:
        if previous["digest"] != digest:
            raise Failure(409, "批次内容不一致")
        return json.loads(previous["result"])

    family = member.family
    current, profile = db.execute("""SELECT workspace_version,revision FROM families
        LEFT JOIN profiles ON family=selector WHERE selector=?""", (family,)).fetchone()
    if (version != member.version or body.get("member") != member.id or body.get("profile") != profile
            or body.get("version") != current or body.get("access") != member.version):
        raise Failure(412, "目标空间或权限已变化，请重新预览")

    book = body.get("book")
    if not isinstance(book, dict) or set(body) - {"id", "member", "version", "access", "profile", "book",
                                                "entries", "accounts", "budgets", "catalog"}:
        raise Failure(400, "复制内容无效")
    source = identifier(book, "id")
    if db.execute("SELECT 1 FROM copy_receipts WHERE family=? AND (id=? OR source=?)",
                  (family, uid, source.lower())).fetchone():
        raise Failure(409, "该账本已复制，请核对原批次")
    for key in ("accounts", "entries", "budgets", "catalog"):
        if not isinstance(body.get(key), list) or not all(isinstance(r, dict) for r in body[key]):
            raise Failure(400, "复制列表不完整")
    if sum(len(body[key]) for key in ("accounts", "entries", "budgets", "catalog")) > 20000:
        raise Failure(413, "单次复制最多两万行")

    insert_rows(db, member, source, body)
    changed(db, family)
    result = dict(id=uid, bookId=source, member=member.id, entries=len(body["entries"]),
                  accounts=len(body["accounts"]), budgets=len(body["budgets"]),
                  income=sum(r["amount"] for r in body["entries"] if r["kind"] == "income"),
                  expense=sum(r["amount"] for r in body["entries"] if r["kind"] == "expense"))
    db.execute("INSERT INTO copy_receipts VALUES (?,?,?,?,?,?)",
               (family, uid, member.id, source.lower(), digest, json.dumps(result)))
    return result


def insert_rows(db, member, source, body):
    # 只创建新记录。分类限于补充缺项，不能通过 previous、图标或原始作者覆盖云端。
    for item in body["catalog"]:
        scope, path = field(item, "scope", 8), field(item, "path", 32)
        if not catalog.contains(db, member.family, scope, path):
            catalog.change(db, member.family, dict(scope=scope, path=path, previous=""))

    def create(resource, row):
        key = identifier(row, "id")
        if db.execute(f"SELECT 1 FROM {resource} WHERE family=? AND id=?", (member.family, key)).fetchone():
            raise Failure(409, "目标已有同编号记录")
        records.write(db, member, "POST", resource, key, row, None, historical=resource == "entries")

    create("books", body["book"])
    accounts = set()
    for row in body["accounts"]:
        if row.get("opening") != 0:
            raise Failure(422, "单账本副本的账户期初必须为零")
        create("accounts", row)
        accounts.add(row["id"])
    used = set()
    for resource in ("entries", "budgets"):
        for row in reversed(body[resource]):
            if row.get("bookId") != source:
                raise Failure(422, "记录不属于所选账本")
            if resource == "entries" and row.get("accountId") is not None:
                account = identifier(row, "accountId")
                if account not in accounts:
                    raise Failure(422, "只能使用本批新建账户")
                used.add(account)
            create(resource, row)
    if used != accounts:
        raise Failure(422, "包含与本账本无关的账户")
