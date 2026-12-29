"""家庭、成员与流水。一次 API 请求对应一个数据库事务。"""

import hashlib
import re
import secrets
import sqlite3
from contextlib import closing
from pathlib import Path
from uuid import uuid4

if __package__:
    from . import workspace, workspace_schema
    from .validation import Failure, field
else:
    import workspace
    import workspace_schema
    from validation import Failure, field


# 初始结构也用于全新数据库，使首次部署和旧版升级走同一条迁移路径。
BASE_SCHEMA = """
CREATE TABLE IF NOT EXISTS families (
  selector TEXT PRIMARY KEY, salt BLOB NOT NULL, verifier BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS members (
  digest BLOB PRIMARY KEY, family TEXT NOT NULL REFERENCES families(selector),
  name TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS entries (
  family TEXT NOT NULL REFERENCES families(selector), id TEXT NOT NULL,
  amount INTEGER NOT NULL CHECK(amount > 0), kind TEXT NOT NULL,
  category TEXT NOT NULL, date TEXT NOT NULL, note TEXT NOT NULL,
  author TEXT NOT NULL, PRIMARY KEY(family, id)
);
CREATE INDEX IF NOT EXISTS by_date ON entries(family, date);
"""


def connect(path, *, create=False):
    # 运行中卷挂载丢失时不能静默创建空账本。
    uri = Path(path).resolve().as_uri() + ("?mode=rwc" if create else "?mode=rw")
    db = sqlite3.connect(uri, timeout=5, uri=True)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys=ON")
    return db


def check_schema(db):
    # 用实际查询检查各表与修订字段，避免只靠库文件存在或版本号判断健康。
    db.execute("""SELECT (SELECT bookId FROM entries LIMIT 1),
                         (SELECT isPrimary FROM books LIMIT 1),
                         (SELECT opening FROM accounts LIMIT 1),
                         (SELECT copyId FROM budgets LIMIT 1),
                         (SELECT itemCount FROM budget_copies LIMIT 1),
                         (SELECT accountId FROM movements LIMIT 1),
                         (SELECT recovery_digest FROM families LIMIT 1),
                         (SELECT owner FROM members LIMIT 1),
                         (SELECT id FROM deleted_resources LIMIT 1)""").fetchone()
    db.execute("SELECT workspace_version,workspace_base,changed_resource,changed_id FROM families LIMIT 1").fetchone()


def upgrade_members(db):
    db.execute("ALTER TABLE families ADD COLUMN recovery_digest BLOB")
    db.execute("ALTER TABLE members ADD COLUMN id TEXT")
    db.execute("ALTER TABLE members ADD COLUMN owner INTEGER NOT NULL DEFAULT 0")
    db.execute("CREATE UNIQUE INDEX member_id ON members(id)")
    db.execute("CREATE UNIQUE INDEX family_owner ON members(family) WHERE owner=1")
    db.execute("CREATE INDEX family_members ON members(family, name)")
    db.execute("ALTER TABLE entries ADD COLUMN author_id TEXT")
    db.execute("ALTER TABLE entries ADD COLUMN revision INTEGER NOT NULL DEFAULT 1")
    db.execute("""CREATE TABLE deleted_entries (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, PRIMARY KEY(family, id))""")

    # 旧版成员只能新增，首个成员即创建者。重名作者无法可靠归属，保留原流水。
    db.execute("UPDATE members SET owner=1 WHERE rowid IN (SELECT min(rowid) FROM members GROUP BY family)")
    for row in db.execute("SELECT rowid FROM members").fetchall():
        db.execute("UPDATE members SET id=? WHERE rowid=?", (str(uuid4()), row["rowid"]))
    db.execute("""UPDATE entries SET author_id=(
        SELECT min(id) FROM members
        WHERE family=entries.family AND name=entries.author HAVING count(*)=1)""")


def initialize(path):
    with closing(connect(path, create=True)) as db, db:
        db.executescript("BEGIN IMMEDIATE;\n" + BASE_SCHEMA)
        version = db.execute("PRAGMA user_version").fetchone()[0]
        if version == 3:
            check_schema(db)
            return
        if version not in (0, 1, 2):
            raise RuntimeError("账本数据版本与当前服务不兼容")
        if version == 0:
            upgrade_members(db)
        if db.execute("PRAGMA foreign_key_check").fetchone():
            raise RuntimeError("旧账本关联异常，请先检查备份")

        if version < 2:
            workspace_schema.upgrade(db)
        workspace_schema.upgrade_sync(db)
        if db.execute("PRAGMA foreign_key_check").fetchone():
            raise RuntimeError("升级后账本关联异常，请先检查备份")
        check_schema(db)
        db.execute("PRAGMA user_version=3")


def digest(token):
    return hashlib.sha256(token.encode()).digest()


def verifier(code, salt):
    # 保留旧库的邀请码验证算法。单个写事务内至多执行一次。
    return hashlib.scrypt(code.encode(), salt=salt, n=16384, r=8, p=1)


def invite(db, family):
    code = family + secrets.token_hex(6).upper()
    salt = secrets.token_bytes(16)
    db.execute("UPDATE families SET salt=?,verifier=? WHERE selector=?",
               (salt, verifier(code, salt), family))
    return code


def reset_recovery(db, family):
    code = family + secrets.token_hex(12).upper()
    db.execute("UPDATE families SET recovery_digest=? WHERE selector=?", (digest(code), family))
    return code


def register(db, body, create, create_key):
    name = field(body, "name", 32)
    token = secrets.token_urlsafe(32)
    response = {"name": name, "owner": create, "token": token}
    if create:
        supplied = body.get("createKey", "")
        if create_key and (not isinstance(supplied, str) or
                           not secrets.compare_digest(supplied.encode(), create_key.encode())):
            raise Failure(403, "建家密钥不正确")
        code = secrets.token_hex(10).upper()
        family, salt = code[:8], secrets.token_bytes(16)
        db.execute("INSERT INTO families(selector,salt,verifier,workspace_version) VALUES (?,?,?,?)",
                   (family, salt, verifier(code, salt), str(uuid4())))
        workspace_schema.create_primary(db, family)
        response["recoveryCode"] = reset_recovery(db, family)
    else:
        code = field(body, "code", 40).upper()
        family = code[:8]
        row = db.execute("SELECT salt,verifier FROM families WHERE selector=?", (family,)).fetchone()
        if (not re.fullmatch("[A-F0-9]{20}", code) or not row
                or not secrets.compare_digest(verifier(code, row["salt"]), row["verifier"])):
            raise Failure(403, "邀请码无效")
    db.execute("INSERT INTO members(digest,family,name,id,owner) VALUES (?,?,?,?,?)",
               (digest(token), family, name, str(uuid4()), create))
    return {**response, "code": code}


def recover(db, body):
    code = field(body, "recoveryCode", 40).upper()
    family = code[:8]
    row = db.execute("""SELECT name,recovery_digest FROM families JOIN members ON selector=family
                        WHERE selector=? AND owner=1""", (family,)).fetchone()
    if (not row or not row["recovery_digest"]
            or not secrets.compare_digest(row["recovery_digest"], digest(code))):
        raise Failure(403, "恢复码无效")
    # 原设备立刻失效。沿用成员 ID，历史流水与重试归属不变。
    token = secrets.token_urlsafe(32)
    db.execute("UPDATE members SET digest=? WHERE family=? AND owner=1", (digest(token), family))
    return {"name": row["name"], "owner": True, "token": token,
            "code": invite(db, family), "recoveryCode": code}


def family_info(db, member):
    rows = db.execute("SELECT id,name,owner FROM members WHERE family=? ORDER BY rowid",
                      (member["family"],))
    return {
        "name": member["name"],
        "owner": bool(member["owner"]),
        "members": [{"id": row["id"], "name": row["name"], "owner": bool(row["owner"]),
                     "current": row["id"] == member["id"]} for row in rows],
    }


def remove_member(db, member, target=None):
    family = member["family"]
    if target is not None:
        if not member["owner"] or target == member["id"]:
            raise Failure(403, "仅创建者可以移除其他成员")
    elif member["owner"]:
        if db.execute("SELECT 1 FROM members WHERE family=? AND owner=0", (family,)).fetchone():
            raise Failure(409, "请先移除其他成员")
        db.execute("DELETE FROM entries WHERE family=?", (family,))
        db.execute("DELETE FROM members WHERE family=?", (family,))
        db.execute("DELETE FROM families WHERE selector=?", (family,))
        return {}

    uid = target or member["id"]
    if not db.execute("DELETE FROM members WHERE family=? AND id=?", (family, uid)).rowcount:
        raise Failure(404, "成员不存在")
    # 匿名化可能影响多笔流水，其他设备下次同步必须获取全量。
    if db.execute("""UPDATE entries SET author='已退出成员',author_id=NULL,revision=revision+1
                     WHERE family=? AND author_id=?""", (family, uid)).rowcount:
        workspace.changed(db, family)
    # 被移除的设备不能使用保存的旧邀请码重新加入。
    return {"code": invite(db, family)} if target else {}


def route(db, method, path, auth, body, if_match, create_key, base=None):
    # 修改前先占有写事务，确保撤销令牌、轮换授权和数据写入不会交错。
    db.execute("BEGIN" if method == "GET" else "BEGIN IMMEDIATE")
    if method == "GET" and path in ("/health", "/api/health"):
        check_schema(db)
        return {"status": "ok"}
    if method == "GET" and path == "/api/setup":
        # 只公开建家表单需要的开关，实际申请仍由 register 校验密钥。
        return {"requiresCreateKey": bool(create_key)}
    if method == "POST":
        if path in ("/api/create", "/api/join"):
            return register(db, body, path == "/api/create", create_key)
        if path == "/api/recover":
            return recover(db, body)
    if not auth.startswith("Bearer "):
        raise Failure(401, "请重新加入家庭")
    member = db.execute("SELECT * FROM members WHERE digest=?", (digest(auth[7:]),)).fetchone()
    if not member:
        raise Failure(401, "请重新加入家庭")
    family = member["family"]
    if method == "GET" and path == "/api/family":
        return family_info(db, member)
    if method == "POST" and path in ("/api/invite", "/api/recovery"):
        if not member["owner"]:
            raise Failure(403, "仅创建者可以更新授权")
        if path == "/api/invite":
            return {"code": invite(db, family)}
        return {"recoveryCode": reset_recovery(db, family)}
    if method == "DELETE":
        if path == "/api/me":
            # 提示和确认之间若有账目变化，保留整个家庭，要求重新核对删除范围。
            if member["owner"] and base is not None:
                version = db.execute("SELECT workspace_version FROM families WHERE selector=?", (family,)).fetchone()[0]
                if base != version:
                    raise Failure(412, "账本已变化，请重新确认注销范围")
            return remove_member(db, member)
        if re.fullmatch(r"/api/members/[0-9a-f-]{36}", path):
            return remove_member(db, member, path.split("/")[-1])
    return workspace.route(db, member, method, path, body, if_match, base)
