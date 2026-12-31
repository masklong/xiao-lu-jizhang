"""请求事务入口。公开动作显式列出，其余请求先确定当前空间再分发。"""

import re

from . import database, exchange, workspace
from .ledger import schema
from .spaces import families, identity
from .validation import Failure


ACCOUNT_PATHS = {"/api/login", "/api/register"}
FAMILY_PATHS = {"/api/create", "/api/join"}
LINK_PATHS = {"/api/spaces/create", "/api/spaces/join"}
LOGIN_LIMIT_PATHS = ACCOUNT_PATHS | FAMILY_PATHS | LINK_PATHS | {"/api/recover"}


def register_family(db, path, body, personal_space=None):
    result, created = families.register(db, body, path.endswith("/create"), personal_space)
    if created:
        schema.create_primary(db, created)
    return result


def route(db, method, path, auth, body, if_match, base=None):
    # 写锁先于鉴权，撤销成员与写入不能交错。提交和回滚由连接上下文负责。
    db.execute("BEGIN" if method == "GET" else "BEGIN IMMEDIATE")
    if method == "GET" and path in ("/health", "/api/health"):
        database.check_schema(db)
        return {"status": "ok"}
    if method == "GET" and path == "/api/setup":
        return {"requiresCreateKey": False}
    if method == "POST":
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
    match = re.fullmatch(r"/api/spaces/([0-9a-f-]{36})(/.*)", path)
    member = identity.require_member(db, auth, match[1] if match else None)
    if match:
        path = "/api" + match[2]
    family = member.family
    if method == "POST" and path in LINK_PATHS:
        if not identity.is_personal(db, family):
            raise Failure(403, "请从个人账号创建或加入家庭")
        return register_family(db, path, body, family)
    if method == "GET" and path == "/api/family":
        info = families.family_info(db, member)
        if identity.is_personal(db, family):
            info["links"] = workspace.linked_families(db, family)
        return info
    if method == "POST" and path in ("/api/invite", "/api/recovery"):
        if not member.owner or identity.is_personal(db, family):
            raise Failure(403, "仅家庭创建者可以更新授权")
        if path == "/api/invite":
            return {"code": families.invite(db, family)}
        return {"recoveryCode": families.reset_recovery(db, family)}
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

    if method == "GET" and path == "/api/excel":
        return workspace.snapshot(db, family)
    if method == "POST" and path in ("/api/excel/preview", "/api/excel/import"):
        return exchange.merge(db, member, body, base, path.endswith("/preview"))
    return workspace.route(db, member, method, path, body, if_match, base)
