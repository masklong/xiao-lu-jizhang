"""家庭创建、邀请、恢复和成员管理，所有写操作由请求事务保护。"""

import hashlib
import json
import re
import secrets
from uuid import uuid4

from . import access
from .identity import Member, digest, issue
from ..validation import Failure, field, identifier


def verifier(code, salt):
    # 保留旧库的邀请码验证算法。单个写事务内至多执行一次。
    return hashlib.scrypt(code.encode(), salt=salt, n=16384, r=8, p=1)


def invite(db, family):
    code = family + secrets.token_hex(6).upper()
    salt = secrets.token_bytes(16)
    db.execute("UPDATE families SET salt=?,verifier=? WHERE selector=?",
               (salt, verifier(code, salt), family))
    db.execute("UPDATE profiles SET inviteVersion=? WHERE family=?", (str(uuid4()), family))
    return code


def stamps(db, family):
    # 仅比较随机代次，不向设备发送校验摘要。旧库未轮换过的码没有代次。
    return dict(db.execute("SELECT inviteVersion,recoveryVersion FROM profiles WHERE family=?", (family,)).fetchone())


def reset_recovery(db, family):
    code = family + secrets.token_hex(12).upper()
    db.execute("UPDATE families SET recovery_digest=? WHERE selector=?", (digest(code), family))
    db.execute("UPDATE profiles SET recoveryVersion=? WHERE family=?", (str(uuid4()), family))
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
        access.create_profile(db, family, "我的家庭")
        response["recoveryCode"] = reset_recovery(db, family)
        response.update(stamps(db, family))
    else:
        code = field(body, "code", 40).upper()
        family = code[:8]
        row = db.execute("SELECT salt,verifier,invitation FROM families JOIN profiles ON family=selector WHERE selector=?", (family,)).fetchone()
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
               (secrets.token_bytes(32), family, name, member_id, create))
    access.add_member(db, member_id, create, access.ALL if create else access.permissions(json.loads(row["invitation"])))
    if not space:
        issue(db, member_id, digest(token), "独立家庭登录", personal=False)
    access.touch(db, family)
    if space:
        # 不签发独立的家庭登录凭据，关联访问始终依赖有效的个人登录。
        db.execute("INSERT INTO family_links VALUES (?,?,?,?)", (space, family, member_id, request))
        del response["token"]
        response.update(id=member_id, family=family)
    return {**response, "code": code}, family if create else None


def recover(db, body):
    code = field(body, "recoveryCode", 40).upper()
    family = code[:8]
    row = db.execute("""SELECT id,name,recovery_digest FROM families JOIN members ON selector=family
                        WHERE selector=? AND owner=1""", (family,)).fetchone()
    if (not row or not row["recovery_digest"]
            or not secrets.compare_digest(row["recovery_digest"], digest(code))):
        raise Failure(403, "恢复码无效")
    db.execute("DELETE FROM family_links WHERE family=? AND member IN (SELECT id FROM members WHERE owner=1)",
               (family,))
    # 原设备立刻失效。沿用成员 ID，历史流水与重试归属不变。
    token = secrets.token_urlsafe(32)
    db.execute("DELETE FROM sessions WHERE member=?", (row["id"],))
    issue(db, row["id"], digest(token), "恢复的家庭登录", personal=False)
    db.execute("UPDATE profiles SET successor=NULL WHERE family=?", (family,))
    access.touch(db, family)
    return {"name": row["name"], "owner": True, "token": token,
            "code": invite(db, family), "recoveryCode": code, **stamps(db, family)}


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
        access.require(member, "members")
        row = db.execute("""SELECT owner,admin,permissions FROM members JOIN grants ON id=member
                            WHERE family=? AND id=?""", (family, target)).fetchone()
        if not row:
            raise Failure(404, "成员不存在")
        if (row["owner"] or target == member.id or
                (not member.owner and (row["admin"] or "members" in json.loads(row["permissions"])))):
            raise Failure(403, "无权移除此成员")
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
    access.touch(db, family)
    if not member.owner:
        restrict_invite(db, family)
        return {}
    return {"code": invite(db, family), **stamps(db, family)}


def information(db, member):
    # 兼容旧 members 字段，授权明细仅供创建者和相应成员管理者使用。
    info = family_info(db, member)
    info["access"] = dict(id=member.id, role=member.role, permissions=sorted(member.permissions),
                          version=member.version)
    if member.account and not db.execute("SELECT 1 FROM profiles WHERE family=?", (member.family,)).fetchone():
        info["access"]["accountId"] = member.account
        links = db.execute("""SELECT m.id,m.name,m.owner,m.family,p.title,p.avatar,g.admin,g.permissions
            FROM family_links l JOIN members m ON m.id=l.member AND m.family=l.family
            JOIN profiles p ON p.family=l.family JOIN grants g ON g.member=m.id
            WHERE l.space=? ORDER BY l.rowid""", (member.family,))
        info["links"] = [dict(row, owner=bool(row["owner"]), admin=bool(row["admin"]),
                              permissions=json.loads(row["permissions"])) for row in links]
        return info

    profile = dict(db.execute("SELECT title,avatar,revision,successor,invitation FROM profiles WHERE family=?",
                              (member.family,)).fetchone())
    profile["invitation"] = json.loads(profile["invitation"])
    if member.owner:
        profile.update(stamps(db, member.family))
    info["profile"] = profile
    if member.owner or "members" in member.permissions:
        rows = db.execute("""SELECT m.id,g.admin,g.permissions,l.member IS NOT NULL AS linked
            FROM members m JOIN grants g ON g.member=m.id LEFT JOIN family_links l ON l.member=m.id
            WHERE m.family=?""", (member.family,))
        info["authorizations"] = {r["id"]: dict(admin=bool(r["admin"]), linked=bool(r["linked"]),
                                                permissions=json.loads(r["permissions"])) for r in rows}
    return info


def restrict_invite(db, family):
    # 防止受限成员以保存的原邀请码另建一个高权限身份。
    db.execute("UPDATE profiles SET invitation='[]' WHERE family=?", (family,))
    invite(db, family)


def manage(db, member, path, body):
    family = member.family
    profile = db.execute("SELECT revision,successor FROM profiles WHERE family=?", (family,)).fetchone()
    if not profile:
        raise Failure(403, "请进入家庭")
    if profile["revision"] != body.get("revision"):
        raise Failure(412, "家庭资料或成员已变化，请刷新")
    if path == "profile":
        if member.role not in ("admin", "owner"):
            raise Failure(403, "无权修改家庭资料")
        title = field(body, "title", 32)
        avatar = field(body, "avatar", 32)
        if avatar not in ("house.fill", "heart.fill", "leaf.fill", "pawprint.fill", "sun.max.fill", "moon.stars.fill"):
            raise Failure(400, "请检查家庭头像")
        db.execute("UPDATE profiles SET title=?,avatar=? WHERE family=?", (title, avatar, family))
    elif path == "accept":
        if not member.account or profile["successor"] != member.id:
            raise Failure(403, "转移申请无效")
        # 旧创建者保留已有业务能力，双方原授权版本与所有旧管理码一并失效。
        owner = db.execute("SELECT id FROM members WHERE family=? AND owner=1", (family,)).fetchone()[0]
        db.execute("UPDATE members SET owner=0 WHERE id=?", (owner,))
        db.execute("UPDATE members SET owner=1 WHERE id=?", (member.id,))
        set_grant(db, owner, False, access.BUSINESS)
        set_grant(db, member.id, False, access.ALL)
        db.execute("UPDATE families SET recovery_digest=NULL WHERE selector=?", (family,))
        db.execute("UPDATE profiles SET recoveryVersion=? WHERE family=?", (str(uuid4()), family))
        db.execute("UPDATE profiles SET successor=NULL WHERE family=?", (family,))
        restrict_invite(db, family)
    elif member.owner:
        if path == "cancel":
            db.execute("UPDATE profiles SET successor=NULL WHERE family=?", (family,))
        else:
            target = identifier(body, "member").lower()
            row = db.execute("""SELECT m.id,l.member,g.permissions FROM members m JOIN grants g ON g.member=m.id
                                LEFT JOIN family_links l ON l.member=m.id
                                WHERE m.family=? AND m.id=? AND m.owner=0""", (family, target)).fetchone()
            if not row:
                raise Failure(404, "找不到可管理的成员")
            if path == "transfer":
                if not row["member"]:
                    raise Failure(422, "请选择关联个人账号的成员")
                db.execute("UPDATE profiles SET successor=? WHERE family=?", (target, family))
            elif path == "permissions":
                role = body.get("role")
                if role not in ("member", "admin"):
                    raise Failure(400, "请核对成员角色")
                caps = access.permissions(body.get("permissions"))
                set_grant(db, target, role == "admin", caps)
                if not set(json.loads(row["permissions"])) <= caps:
                    restrict_invite(db, family)
                db.execute("UPDATE profiles SET successor=NULL WHERE family=? AND successor=?", (family, target))
            else:
                raise Failure(404, "操作不存在")
    else:
        raise Failure(403, "仅创建者可以执行此操作")
    access.touch(db, family)
    return {}


def set_grant(db, target, admin, permissions):
    db.execute("UPDATE grants SET admin=?,permissions=?,version=? WHERE member=?",
               (admin, access.encode(permissions), str(uuid4()), target))
