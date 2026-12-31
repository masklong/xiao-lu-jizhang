"""请求事务入口。公开动作显式列出，其余请求先确定当前空间再分发。"""

import re

from . import authorization, copies, database, exchange, todos, workspace
from .changes import changed
from .ledger import schema
from .spaces import access, families, identity
from .validation import Failure


ACCOUNT_PATHS = {"/api/login", "/api/register"}
FAMILY_PATHS = {"/api/create", "/api/join"}
LINK_PATHS = {"/api/spaces/create", "/api/spaces/join"}
LOGIN_LIMIT_PATHS = ACCOUNT_PATHS | FAMILY_PATHS | LINK_PATHS | {"/api/recover", "/api/account/reset", "/api/account/password", "/api/account/key"}


def register_family(db, path, body, personal_space=None):
    result, created = families.register(db, body, path.endswith("/create"), personal_space)
    if created:
        schema.create_primary(db, created)
    return result


def linked_path(path):
    return re.fullmatch(r"/api/spaces/([0-9a-f-]{36})(/.*)", path)


def response_version(db, path, auth):
    # SQLite 事务结束后组装大响应，发送前再核对同一会话、成员和授权代次。
    match = linked_path(path)
    member = identity.require_member(db, auth, match[1] if match else None)
    return member.session, member.id, member.version


def route(db, method, path, auth, body, if_match, base=None, version=None, *, preflight=False):
    # 写锁先于鉴权，撤销成员与写入不能交错。提交和回滚由连接上下文负责。
    db.execute("BEGIN" if method == "GET" else "BEGIN IMMEDIATE")
    if method == "GET" and path in ("/health", "/api/health"):
        database.check_schema(db)
        return {"status": "ok"}
    if method == "GET" and path == "/api/setup":
        return {"requiresCreateKey": False}
    if method == "POST":
        if path == "/api/account/reset":
            return identity.reset_password(db, body)
        if path in ACCOUNT_PATHS:
            result, created = identity.authenticate(db, body, login=path == "/api/login")
            if created:
                schema.create_primary(db, created, personal=True)
            return result
        if path in FAMILY_PATHS:
            return register_family(db, path, body)
        if path == "/api/recover":
            return families.recover(db, body)

    # 旧版独立家庭令牌和个人令牌共用入口，显式空间路径必须再验证关联。
    match = linked_path(path)
    member = identity.require_member(db, auth, match[1] if match else None)
    if match:
        path = "/api" + match[2]
    family = member.family
    if method == "DELETE" and path == "/api/session":
        db.execute("DELETE FROM sessions WHERE id=?", (member.session,))
        return {}
    if path.startswith("/api/account/"):
        if match or not member.account:
            raise Failure(403, "请从个人账号操作")
        if method == "GET" and path == "/api/account/devices":
            return identity.devices(db, member)
        if method == "DELETE" and (device := re.fullmatch(r"/api/account/devices/([0-9a-f-]{36})", path)):
            return identity.devices(db, member, device[1])
        if method == "POST" and path in ("/api/account/key", "/api/account/password"):
            return identity.change_secret(db, member, body, recovery=path.endswith("/key"))
        raise Failure(404, "账号操作不存在")
    if method == "POST" and path in LINK_PATHS:
        if not identity.is_personal(db, family):
            raise Failure(403, "请从个人账号创建或加入家庭")
        return register_family(db, path, body, family)
    if method == "GET" and path == "/api/family":
        return families.information(db, member)
    if version and member.version != version:
        raise Failure(403, "成员授权已变化，请重新读取家庭")
    if method == "POST" and path.startswith("/api/family/"):
        return families.manage(db, member, path.removeprefix("/api/family/"), body)
    if method == "POST" and path in ("/api/invite", "/api/recovery"):
        if not member.owner or identity.is_personal(db, family):
            raise Failure(403, "仅家庭创建者可以更新授权")
        if path == "/api/invite":
            if "permissions" in body:
                if db.execute("SELECT revision FROM profiles WHERE family=?", (family,)).fetchone()[0] != body.get("revision"):
                    raise Failure(412, "邀请范围已变化，请刷新后重试")
                caps = access.permissions(body["permissions"])
                if "members" in caps:
                    raise Failure(422, "不可通过邀请码授予管理权")
                db.execute("UPDATE profiles SET invitation=? WHERE family=?", (access.encode(caps), family))
            access.touch(db, family)
            return {"code": families.invite(db, family), **families.stamps(db, family)}
        return {"recoveryCode": families.reset_recovery(db, family), **families.stamps(db, family)}
    if method == "DELETE":
        if path == "/api/me":
            if member.owner and base is not None:
                workspace.check_deletion_version(db, family, base)
            result = families.remove_member(db, member)
            if not member.owner:
                workspace.member_removed(db, family, member.id)
            return result
        if target := re.fullmatch(r"/api/members/([0-9a-f-]{36})", path):
            result = families.remove_member(db, member, target[1])
            workspace.member_removed(db, family, target[1])
            return result

    if method == "POST" and path == "/api/copies":
        return copies.commit(db, member, body, version)
    if method == "GET" and (batch := re.fullmatch(r"/api/copies/([0-9a-f-]{36})", path)):
        return copies.lookup(db, member, batch[1])
    authorization.authorize(db, member, method, path, body, version)
    if preflight:
        return {}
    if path == "/api/todos" and method in ("GET", "POST"):
        if method == "POST":
            todos.change(db, member, body, if_match)
            changed(db, family)
        return authorization.tasks(db, member)
    if method == "GET" and path == "/api/excel":
        return workspace.snapshot(db, family)
    if method == "POST" and path in ("/api/excel/preview", "/api/excel/import"):
        result = exchange.merge(db, member, body, base, path.endswith("/preview"))
        return result if path.endswith("/preview") else authorization.project(member, result)
    return workspace.route(db, member, method, path, body, if_match, base)
