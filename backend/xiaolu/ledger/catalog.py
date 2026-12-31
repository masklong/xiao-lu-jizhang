"""按空间维护自定义账户类型、收支分类。历史流水仍使用可读的分类全名。"""

import base64
import io
import re
import struct
import unicodedata
from uuid import uuid4

from PIL import Image

from ..validation import Failure, field


KINDS = {"cash": "现金", "bank": "储蓄卡", "wallet": "电子钱包", "wechat": "微信",
         "alipay": "支付宝", "investment": "投资理财", "receivable": "应收款",
         "credit": "信用卡", "loan": "贷款", "other": "其他"}
DEFAULTS = {"account": tuple(KINDS.values()), "expense": ("餐饮", "购物", "交通", "居家", "育儿", "医疗", "娱乐", "其他"),
            "income": ("工资", "奖金", "红包", "其他")}
SEPARATOR = " / "


def income_names(paths):
    # 历史二级收入改为独立名称。遇到已有同名一级分类时加序号，不能并账。
    reserved = {unicodedata.normalize("NFC", name) for name in paths} | set(DEFAULTS["income"])
    result = {}
    for path in sorted(set(paths)):
        if SEPARATOR not in path:
            continue
        name = unicodedata.normalize("NFC", path.replace(SEPARATOR, " · "))[:32]
        candidate = name
        index = 1
        while candidate in reserved:
            index += 1
            suffix = f" ({index})"
            candidate = name[:32 - len(suffix)] + suffix
        result[path] = candidate
        reserved.add(candidate)
    return result


def upgrade(db):
    db.execute("ALTER TABLE catalog ADD COLUMN icon TEXT NOT NULL DEFAULT ''")
    rows = db.execute("""SELECT family,path FROM catalog WHERE scope='income'
                         UNION SELECT family,category FROM entries WHERE kind='income'""")
    spaces = {}
    for family, path in rows:
        spaces.setdefault(family, []).append(path)
    for family, paths in spaces.items():
        mapping = income_names(paths)
        for old, name in mapping.items():
            db.execute("UPDATE catalog SET path=? WHERE family=? AND scope='income' AND path=?", (name, family, old))
            db.execute("""UPDATE entries SET category=?, revision=revision+1
                          WHERE family=? AND kind='income' AND category=?""", (name, family, old))
        if mapping:
            db.execute("""UPDATE families SET workspace_version=?,workspace_base=NULL,
                          changed_resource=NULL,changed_id=NULL WHERE selector=?""", (str(uuid4()), family))


def read(db, family):
    rows = db.execute("SELECT scope,path,icon FROM catalog WHERE family=? ORDER BY rowid", (family,))
    return [dict(row) for row in rows]


def snapshot(db, family):
    # 内置项的图标覆盖不参与自定义分类枚举，旧客户端也不会重复列出内置项。
    items, icons = [], {}
    for row in read(db, family):
        scope, path = row["scope"], row["path"]
        if row["icon"]:
            icons.setdefault(scope, {})[path] = row["icon"]
        if path not in DEFAULTS[scope]:
            items.append(dict(scope=scope, path=path))
    result = {}
    if items:
        result["catalog"] = items
    if icons:
        result["catalogIcons"] = icons
    return result


def validate_icon(value):
    if not isinstance(value, str) or len(value) > 12293:
        raise Failure(400, "请检查图标格式或大小")
    if not value or re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,63}", value):
        return
    if not value.startswith("jpeg:"):
        raise Failure(400, "请检查图标格式")
    try:
        data = base64.b64decode(value[5:], validate=True)
        with Image.open(io.BytesIO(data), formats=["JPEG"]) as image:
            if image.size != (96, 96) or 34853 in image.getexif() or not data.endswith(b"\xff\xd9"):
                raise ValueError()
            image.load()
    except (ValueError, OSError, SyntaxError, IndexError, TypeError, struct.error, Image.DecompressionBombError) as exc:
        raise Failure(400, "图片无效，请重新选择") from exc


def has_children(db, family, path):
    return db.execute("""SELECT 1 FROM catalog WHERE family=? AND scope='expense'
                         AND instr(path,?)=1 LIMIT 1""", (family, path + SEPARATOR)).fetchone() is not None


def check_entry(db, family, values, current, historical=False):
    # 原分类不变时允许编辑旧账。新建、再记一笔、改变方向或分类都执行当前规则。
    kind, path = values["kind"], values["category"]
    if current and (current["kind"], current["category"]) == (kind, path):
        return
    if kind == "income":
        if "/" in path:
            raise Failure(422, "收入只能使用一级分类")
    elif "/" in path:
        if not contains(db, family, kind, path):
            raise Failure(422, "请选择已有二级分类")
    elif not historical and has_children(db, family, path):
        raise Failure(422, "请选择二级分类")


def contains(db, family, scope, path):
    if scope not in DEFAULTS:
        raise Failure(400, "分类类型无效")
    return path in DEFAULTS[scope] or db.execute(
        "SELECT 1 FROM catalog WHERE family=? AND scope=? AND path=?", (family, scope, path)).fetchone() is not None


def validate(db, family, scope, path):
    parts = path.split(SEPARATOR)
    if (scope not in DEFAULTS or not 1 <= len(path) <= 32 or len(parts) > 2
            or any(not part or part.strip() != part or "/" in part for part in parts)
            or (scope != "expense" and len(parts) != 1)):
        raise Failure(400, "请检查类型或两级分类名称")
    if len(parts) == 2 and not contains(db, family, scope, parts[0]):
        raise Failure(422, "请先添加一级分类")


def change(db, family, body):
    scope = field(body, "scope", 8)
    old = unicodedata.normalize("NFC", field(body, "previous", 32, False))
    path = unicodedata.normalize("NFC", field(body, "path", 32, False))
    if scope not in DEFAULTS or not (old or path):
        raise Failure(400, "请检查分类或类型")
    previous = db.execute("SELECT icon FROM catalog WHERE family=? AND scope=? AND path=?",
                          (family, scope, old)).fetchone()
    icon = body.get("icon", previous[0] if previous else "")
    validate_icon(icon)
    if path:
        validate(db, family, scope, path)
        if old == path:
            if not contains(db, family, scope, path) or "icon" not in body:
                raise Failure(422, "类型或分类已不存在")
            if not icon and path in DEFAULTS[scope]:
                db.execute("DELETE FROM catalog WHERE family=? AND scope=? AND path=?", (family, scope, path))
            else:
                db.execute("""INSERT INTO catalog(family,scope,path,icon) VALUES (?,?,?,?)
                              ON CONFLICT(family,scope,path) DO UPDATE SET icon=excluded.icon""",
                           (family, scope, path, icon))
            return
        if contains(db, family, scope, path):
            raise Failure(409, "已存在同名项目")
    if old:
        if old in DEFAULTS[scope] or not contains(db, family, scope, old):
            raise Failure(422, "内置或已移除的项目不可修改")
        # 不隐式改写历史账目、预算或账户属性。父项只有在子项清空后才能移除。
        if scope == "account":
            used = db.execute("SELECT 1 FROM accounts WHERE family=? AND kind=?", (family, "custom:" + old)).fetchone()
        else:
            used = db.execute("""SELECT 1 FROM entries WHERE family=? AND kind=? AND category=?
                UNION ALL SELECT 1 FROM entry_splits WHERE family=? AND ?='expense' AND category=?
                UNION ALL SELECT 1 FROM budgets WHERE family=? AND ?='expense' AND category=?
                UNION ALL SELECT 1 FROM catalog WHERE family=? AND scope=? AND instr(path,?)=1 LIMIT 1""",
                (family, scope, old, family, scope, old, family, scope, old, family, scope, old + SEPARATOR)).fetchone()
        if used or path.startswith(old + SEPARATOR):
            raise Failure(422, "仍有子分类或关联记录")
        db.execute("DELETE FROM catalog WHERE family=? AND scope=? AND path=?", (family, scope, old))
    if path:
        db.execute("INSERT INTO catalog(family,scope,path,icon) VALUES (?,?,?,?)", (family, scope, path, icon))
