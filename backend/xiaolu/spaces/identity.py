"""账号凭据和设备会话。关联家庭只借用个人会话，不派生第二个令牌。"""

import hashlib
import json
import secrets
from dataclasses import dataclass
from time import time
from uuid import uuid4

from . import access
from ..validation import Failure, field


@dataclass(frozen=True, slots=True)
class Member:
    """当前事务已验证的身份，不携带密码或令牌。"""

    family: str
    id: str
    name: str
    owner: bool
    role: str
    permissions: frozenset
    version: str
    session: str
    account: str | None


def digest(token):
    return hashlib.sha256(token.encode()).digest()


def upgrade(db):
    db.execute("""CREATE TABLE identities (
        subject TEXT PRIMARY KEY, space TEXT UNIQUE NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        salt BLOB NOT NULL, password_hash BLOB NOT NULL)""")


def upgrade_links(db):
    db.execute("""CREATE TABLE family_links (
        space TEXT NOT NULL REFERENCES identities(space),
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        member TEXT UNIQUE NOT NULL REFERENCES members(id) ON DELETE CASCADE,
        request TEXT NOT NULL, PRIMARY KEY(space,family), UNIQUE(space,request))""")


def is_personal(db, family):
    return db.execute("SELECT 1 FROM users WHERE space=?", (family,)).fetchone() is not None


def issue(db, uid, token_hash, device, *, personal):
    now = int(time())
    expiry = now + (90 if personal else 365) * 86400
    db.execute("DELETE FROM sessions WHERE member=? AND expires<=?", (uid, now))
    db.execute("INSERT INTO sessions VALUES (?,?,?,?,?,?)",
               (str(uuid4()), token_hash, uid, device, now, expiry))


def password_hash(body, salt, key="password"):
    password = body.get(key)
    if not isinstance(password, str) or not 8 <= len(password) <= 128 or not password.strip():
        raise Failure(400, "密码需为 8 到 128 个字符")
    return hashlib.scrypt(password.encode(), salt=salt, n=32768, r=8, p=1, maxmem=67108864)


def authenticate(db, body, *, login):
    name = field(body, "username", 32)
    subject = "password:" + name.casefold()
    row = db.execute("SELECT * FROM identities WHERE subject=?", (subject,)).fetchone()
    salt = row["salt"] if row else secrets.token_bytes(16)
    hashed = password_hash(body, salt)
    if login:
        if not row or not secrets.compare_digest(hashed, row["password_hash"]):
            raise Failure(403, "账号或密码错误")
    elif row:
        raise Failure(409, "账号已注册")

    token = secrets.token_urlsafe(32)
    if row:
        space = row["space"]
        uid, name = db.execute("SELECT id,name FROM members WHERE family=? AND owner=1", (space,)).fetchone()
    else:
        space, uid = str(uuid4()), str(uuid4())
        db.execute("""INSERT INTO families(selector,salt,verifier,workspace_version)
                      VALUES (?,X'',X'',?)""", (space, str(uuid4())))
        db.execute("INSERT INTO identities VALUES (?,?,?,?)", (subject, space, salt, hashed))
        db.execute("INSERT INTO users(id,space) VALUES (?,?)", (str(uuid4()), space))
        db.execute("INSERT INTO members(digest,family,name,id,owner) VALUES (?,?,?,?,1)",
                   (secrets.token_bytes(32), space, name, uid))
        access.add_member(db, uid, True)
    device = field(body, "device", 64) if "device" in body else "未命名设备"
    issue(db, uid, digest(token), device, personal=True)
    account = db.execute("SELECT id FROM users WHERE space=?", (space,)).fetchone()[0]
    result = dict(name=name, owner=True, personal=True, token=token, code="", accountId=account)
    return result, None if row else space


def require_member(db, auth, linked_id=None):
    if not auth.startswith("Bearer "):
        raise Failure(401, "请重新登录")
    login = db.execute("""SELECT s.id,s.member,m.family,u.id AS account FROM sessions s
        JOIN members m ON m.id=s.member LEFT JOIN users u ON u.space=m.family
        WHERE s.digest=? AND s.expires>?""", (digest(auth[7:]), int(time()))).fetchone()
    if not login:
        raise Failure(401, "登录已失效")
    uid = login["member"]
    if linked_id is not None:
        if not login["account"] or not db.execute("""SELECT 1 FROM family_links l JOIN members m
                ON m.id=l.member AND m.family=l.family JOIN profiles p ON p.family=l.family
                WHERE l.space=? AND l.member=?""", (login["family"], linked_id)).fetchone():
            raise Failure(410, "家庭成员身份已失效，请返回个人账本")
        uid = linked_id
    row = db.execute("""SELECT m.*,g.admin,g.permissions,g.version FROM members m
                        JOIN grants g ON g.member=m.id WHERE m.id=?""", (uid,)).fetchone()
    if not row:
        raise Failure(403, "无法确认成员权限")
    role = "admin" if row["admin"] else "member"
    if row["owner"]:
        role = "owner"
    return Member(row["family"], uid, row["name"], bool(row["owner"]), role,
                  access.permissions(json.loads(row["permissions"])), row["version"], login["id"], login["account"])


def devices(db, member, target=None):
    if target:
        if target == member.session or not db.execute(
                "DELETE FROM sessions WHERE id=? AND member=? AND expires>?",
                (target, member.id, int(time()))).rowcount:
            raise Failure(404, "找不到其他设备")
        return {}
    rows = db.execute("""SELECT id,device,created,expires FROM sessions
        WHERE member=? AND expires>? ORDER BY created DESC,rowid DESC""", (member.id, int(time())))
    return {"devices": [dict(row, current=row["id"] == member.session) for row in rows]}


def change_secret(db, member, body, *, recovery):
    row = db.execute("SELECT * FROM identities WHERE space=?", (member.family,)).fetchone()
    if not secrets.compare_digest(password_hash(body, row["salt"]), row["password_hash"]):
        raise Failure(403, "原密码错误")
    if recovery:
        key = secrets.token_hex(16).upper()
        db.execute("UPDATE users SET recovery=? WHERE id=?", (digest(key), member.account))
        return {"key": key}
    replace_password(db, body, member.family, member.session)
    return {}


def replace_password(db, body, space, keep=None):
    salt = secrets.token_bytes(16)
    db.execute("UPDATE identities SET salt=?,password_hash=? WHERE space=?",
               (salt, password_hash(body, salt, "newPassword"), space))
    db.execute("UPDATE users SET recovery=NULL WHERE space=?", (space,))
    db.execute("""DELETE FROM sessions WHERE member IN (SELECT id FROM members WHERE family=?)
                  AND id IS NOT ?""", (space, keep))


def reset_password(db, body):
    subject = "password:" + field(body, "username", 32).casefold()
    key = digest(field(body, "key", 32).upper())
    row = db.execute("SELECT space,recovery FROM users JOIN identities USING(space) WHERE subject=?", (subject,)).fetchone()
    if not row or not row["recovery"] or not secrets.compare_digest(key, row["recovery"]):
        raise Failure(403, "账号或恢复密钥无效")
    replace_password(db, body, row["space"])
    return {}
