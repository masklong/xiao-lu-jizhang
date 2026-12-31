"""个人登录、令牌和关联家庭的逐请求鉴权。"""

import hashlib
import secrets
from dataclasses import dataclass
from uuid import uuid4

from ..validation import Failure, field


@dataclass(frozen=True, slots=True)
class Member:
    """在当前事务内有效的成员。业务代码不接收密码、令牌或摘要。"""

    family: str
    id: str
    name: str
    owner: bool


def digest(token):
    return hashlib.sha256(token.encode()).digest()


def upgrade(db):
    db.execute("""CREATE TABLE identities (
        subject TEXT PRIMARY KEY, space TEXT UNIQUE NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        salt BLOB NOT NULL, password_hash BLOB NOT NULL)""")


def authenticate(db, body, *, login):
    name = field(body, "username", 32)
    password = body.get("password")
    if not isinstance(password, str) or not 8 <= len(password) <= 128 or not password.strip():
        raise Failure(400, "密码需为 8 到 128 个字符")
    subject = "password:" + name.casefold()

    row = db.execute("SELECT * FROM identities WHERE subject=?", (subject,)).fetchone()
    salt = row["salt"] if row else secrets.token_bytes(16)
    password_hash = hashlib.scrypt(password.encode(), salt=salt, n=32768, r=8, p=1, maxmem=67108864)
    if login:
        if not row or not secrets.compare_digest(password_hash, row["password_hash"]):
            raise Failure(403, "账号或密码错误")
    elif row:
        raise Failure(409, "账号已注册")

    # 沿用账本分区和权限检查，私人分区没有可用的邀请码或恢复码。
    token = secrets.token_urlsafe(32)
    token_hash = digest(token)
    if row:
        space = row["space"]
        name = db.execute("SELECT name FROM members WHERE family=? AND owner=1", (space,)).fetchone()[0]
        db.execute("UPDATE members SET digest=? WHERE family=? AND owner=1", (token_hash, space))
    else:
        space = str(uuid4())
        db.execute("""INSERT INTO families(selector,salt,verifier,workspace_version)
                      VALUES (?,X'',X'',?)""", (space, str(uuid4())))
        db.execute("INSERT INTO identities VALUES (?,?,?,?)", (subject, space, salt, password_hash))
        db.execute("INSERT INTO members(digest,family,name,id,owner) VALUES (?,?,?,?,1)",
                   (token_hash, space, name, str(uuid4())))
    result = dict(name=name, owner=True, personal=True, token=token, code="")
    return result, None if row else space


def upgrade_links(db):
    # 成员身份仍由家庭管理，移除成员会立即撤销关联。个人账号不能带着关联注销。
    db.execute("""CREATE TABLE family_links (
        space TEXT NOT NULL REFERENCES identities(space),
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        member TEXT UNIQUE NOT NULL REFERENCES members(id) ON DELETE CASCADE,
        request TEXT NOT NULL, PRIMARY KEY(space,family), UNIQUE(space,request))""")


def is_personal(db, family):
    return db.execute("SELECT 1 FROM identities WHERE space=?", (family,)).fetchone() is not None


def require_member(db, auth, linked_id=None):
    # 成员编号只定位个人账号已关联的家庭，失效时不能回落到个人空间。
    if not auth.startswith("Bearer "):
        raise Failure(401, "请重新加入家庭")
    row = db.execute("SELECT family,id,name,owner FROM members WHERE digest=?", (digest(auth[7:]),)).fetchone()
    if not row:
        raise Failure(401, "请重新加入家庭")
    if linked_id is not None:
        row = db.execute("""SELECT m.family,m.id,m.name,m.owner FROM family_links l
                            JOIN members m ON m.id=l.member AND m.family=l.family
                            WHERE l.space=? AND l.member=?""", (row["family"], linked_id)).fetchone()
        if not row:
            raise Failure(410, "家庭成员身份已失效，请返回个人账本")
    return Member(row["family"], row["id"], row["name"], bool(row["owner"]))
