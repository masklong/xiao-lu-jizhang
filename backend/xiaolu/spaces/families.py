"""家庭创建、邀请、恢复和成员管理，所有写操作由请求事务保护。"""

import hashlib
import re
import secrets
from uuid import uuid4

from .identity import Member, digest
from ..validation import Failure, field, identifier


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


def register(db, body, create, space=None):
    name = field(body, "name", 32)
    token = secrets.token_urlsafe(32)
    response = {"name": name, "owner": create, "token": token}
    if create:
        code = secrets.token_hex(10).upper()
        family, salt = code[:8], secrets.token_bytes(16)
        db.execute("INSERT INTO families(selector,salt,verifier,workspace_version) VALUES (?,?,?,?)",
                   (family, salt, verifier(code, salt), str(uuid4())))
        response["recoveryCode"] = reset_recovery(db, family)
    else:
        code = field(body, "code", 40).upper()
        family = code[:8]
        row = db.execute("SELECT salt,verifier FROM families WHERE selector=?", (family,)).fetchone()
        if (not re.fullmatch("[A-F0-9]{20}", code) or not row
                or not secrets.compare_digest(verifier(code, row["salt"]), row["verifier"])):
            raise Failure(403, "邀请码无效")
    member_id = str(uuid4())
    if space:
        request = identifier(body, "id").lower()
        if db.execute("SELECT 1 FROM family_links WHERE space=? AND (family=? OR request=?)",
                      (space, family, request)).fetchone():
            raise Failure(409, "家庭已关联，请刷新后切换")
    db.execute("INSERT INTO members(digest,family,name,id,owner) VALUES (?,?,?,?,?)",
               (digest(token), family, name, member_id, create))
    if space:
        # 不签发独立的家庭登录凭据，关联访问始终依赖有效的个人登录。
        db.execute("INSERT INTO family_links VALUES (?,?,?,?)", (space, family, member_id, request))
        del response["token"]
        response.update(id=member_id, family=family)
    return {**response, "code": code}, family if create else None


def recover(db, body):
    code = field(body, "recoveryCode", 40).upper()
    family = code[:8]
    row = db.execute("""SELECT name,recovery_digest FROM families JOIN members ON selector=family
                        WHERE selector=? AND owner=1""", (family,)).fetchone()
    if (not row or not row["recovery_digest"]
            or not secrets.compare_digest(row["recovery_digest"], digest(code))):
        raise Failure(403, "恢复码无效")
    db.execute("DELETE FROM family_links WHERE family=? AND member IN (SELECT id FROM members WHERE owner=1)",
               (family,))
    # 原设备立刻失效。沿用成员 ID，历史流水与重试归属不变。
    token = secrets.token_urlsafe(32)
    db.execute("UPDATE members SET digest=? WHERE family=? AND owner=1", (digest(token), family))
    return {"name": row["name"], "owner": True, "token": token,
            "code": invite(db, family), "recoveryCode": code}


def family_info(db, member: Member):
    rows = db.execute("SELECT id,name,owner FROM members WHERE family=? ORDER BY rowid",
                      (member.family,))
    return {
        "name": member.name,
        "owner": bool(member.owner),
        "members": [{"id": row["id"], "name": row["name"], "owner": bool(row["owner"]),
                     "current": row["id"] == member.id} for row in rows],
    }


def remove_member(db, member: Member, target=None):
    family = member.family
    if target is not None:
        if not member.owner or target == member.id:
            raise Failure(403, "仅创建者可以移除其他成员")
    elif member.owner:
        if db.execute("SELECT 1 FROM family_links WHERE space=?", (family,)).fetchone():
            raise Failure(409, "请先解除关联的家庭身份")
        if db.execute("SELECT 1 FROM members WHERE family=? AND owner=0", (family,)).fetchone():
            raise Failure(409, "请先移除其他成员")
        # 家庭资源由外键级联删除，成员和空间必须在同一事务撤销。
        db.execute("DELETE FROM members WHERE family=?", (family,))
        db.execute("DELETE FROM families WHERE selector=?", (family,))
        return {}

    uid = target or member.id
    if not db.execute("DELETE FROM members WHERE family=? AND id=?", (family, uid)).rowcount:
        raise Failure(404, "成员不存在")
    # 被移除的设备不能使用保存的旧邀请码重新加入。
    return {"code": invite(db, family)} if target else {}
