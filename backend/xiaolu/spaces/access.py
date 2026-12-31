"""成员能力与资料修订。管理身份不隐含任何财务能力。"""

import json
from uuid import uuid4

from ..validation import Failure

DEPENDENCIES = {
    "members": set(), "read": set(), "write": {"read"}, "assets": {"read"},
    "budget": {"read"}, "export": {"read", "assets"},
    "import": {"read", "write", "assets", "budget"}, "todos": set(),
}
BUSINESS = frozenset(DEPENDENCIES) - {"members"}
ALL = frozenset(DEPENDENCIES)


def encode(values):
    return json.dumps(sorted(values))


def permissions(values):
    if (not isinstance(values, list) or not all(isinstance(v, str) and v in ALL for v in values)
            or len(values) != len(set(values))):
        raise Failure(400, "请核对成员权限")
    result = frozenset(values)
    if any(not DEPENDENCIES[v] <= result for v in result):
        raise Failure(422, "缺少所需的关联权限")
    return result


def require(member, *keys):
    if not member.permissions.issuperset(keys):
        raise Failure(403, "当前成员没有此操作权限")


def add_member(db, uid, owner, grants=BUSINESS):
    db.execute("INSERT INTO grants(member,admin,permissions,version) VALUES (?,0,?,?)",
               (uid, encode(ALL if owner else grants), str(uuid4())))


def create_profile(db, family, title):
    db.execute("INSERT INTO profiles(family,title,revision,invitation) VALUES (?,?,?,?)",
               (family, title, str(uuid4()), encode(BUSINESS)))


def touch(db, family):
    db.execute("UPDATE profiles SET revision=? WHERE family=?", (str(uuid4()), family))


def upgrade(db):
    # 只新增表。成员原 digest 迁为一条会话，今后绝不作为第二个登录入口。
    from .identity import issue

    before = migration_totals(db)

    db.execute("""CREATE TABLE users(
        id TEXT PRIMARY KEY, space TEXT UNIQUE NOT NULL REFERENCES identities(space) ON DELETE CASCADE,
        recovery BLOB)""")
    db.execute("""CREATE TABLE sessions(
        id TEXT PRIMARY KEY, digest BLOB UNIQUE NOT NULL,
        member TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
        device TEXT NOT NULL, created INTEGER NOT NULL, expires INTEGER NOT NULL)""")
    db.execute("CREATE INDEX active_sessions ON sessions(member,expires)")
    db.execute("""CREATE TABLE profiles(
        family TEXT PRIMARY KEY REFERENCES families(selector) ON DELETE CASCADE,
        title TEXT NOT NULL, avatar TEXT NOT NULL DEFAULT 'house.fill', revision TEXT NOT NULL,
        invitation TEXT NOT NULL, inviteVersion TEXT, recoveryVersion TEXT,
        successor TEXT REFERENCES members(id) ON DELETE SET NULL)""")
    db.execute("""CREATE TABLE grants(
        member TEXT PRIMARY KEY REFERENCES members(id) ON DELETE CASCADE,
        admin INTEGER NOT NULL CHECK(admin IN (0,1)), permissions TEXT NOT NULL, version TEXT NOT NULL)""")
    db.execute("""CREATE TABLE copy_receipts(
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, member TEXT NOT NULL, source TEXT NOT NULL, digest BLOB NOT NULL, result TEXT NOT NULL,
        PRIMARY KEY(family,id), UNIQUE(family,source))""")
    for space, in db.execute("SELECT space FROM identities"):
        db.execute("INSERT INTO users(id,space) VALUES (?,?)", (str(uuid4()), space))
    for family, title in db.execute("""SELECT family,name FROM books WHERE isPrimary=1
                                       AND NOT EXISTS(SELECT 1 FROM identities WHERE space=family)"""):
        create_profile(db, family, title)
    rows = db.execute("""SELECT m.*,l.member AS linked,u.id AS account FROM members m
                         LEFT JOIN family_links l ON l.member=m.id LEFT JOIN users u ON u.space=m.family""")
    for row in rows:
        add_member(db, row["id"], row["owner"])
        if not row["linked"]:
            issue(db, row["id"], row["digest"], "升级前的设备", personal=bool(row["account"]))
    validate(db)
    if before != migration_totals(db):
        raise RuntimeError("升级前后账目或成员数量不一致")


def migration_totals(db):
    # 只在升级时逐分区核对，累计使用 Python 整数，避免大账本的 SQLite sum 溢出。
    totals = {}
    for family, kind, amount in db.execute("SELECT family,kind,amount FROM entries"):
        count, total = totals.get((family, kind), (0, 0))
        totals[family, kind] = count + 1, total + amount
    for table in ("members", "family_links", "books", "accounts", "entry_splits", "budgets",
                  "movements", "todo_plans", "todo_results"):
        totals[table] = dict(db.execute(f"SELECT family,count(*) FROM {table} GROUP BY family"))
    return totals


def validate(db):
    # 原有分区必须能唯一解析为个人空间或家庭。拒绝损坏关联，不能静默补建或扩大授权。
    if (db.execute("""SELECT 1 FROM families f LEFT JOIN users u ON u.space=f.selector
            LEFT JOIN profiles p ON p.family=f.selector WHERE (u.id IS NULL)=(p.family IS NULL)
            OR (SELECT count(*) FROM books WHERE family=f.selector AND isPrimary=1)<>1
            OR (SELECT count(*) FROM members WHERE family=f.selector AND owner=1)<>1
            OR (u.id IS NOT NULL AND (SELECT count(*) FROM members WHERE family=f.selector)<>1)""").fetchone()
            or db.execute("""SELECT 1 FROM family_links l JOIN members m ON m.id=l.member
                LEFT JOIN profiles p ON p.family=l.family WHERE m.family<>l.family OR p.family IS NULL""").fetchone()
            or db.execute("SELECT 1 FROM members WHERE id IS NULL OR id NOT IN (SELECT member FROM grants)").fetchone()
            or db.execute("SELECT 1 FROM identities WHERE space NOT IN (SELECT space FROM users)").fetchone()
            or db.execute("""SELECT 1 FROM profiles p JOIN members m ON p.successor=m.id
                             WHERE m.family<>p.family OR m.owner=1""").fetchone()
            or db.execute("SELECT 1 FROM sessions JOIN family_links USING(member)").fetchone()
            or db.execute("PRAGMA foreign_key_check").fetchone()):
        raise RuntimeError("账号或家庭归属异常，请核对备份")
    for row in db.execute("SELECT permissions FROM grants UNION SELECT invitation FROM profiles"):
        permissions(json.loads(row[0]))
