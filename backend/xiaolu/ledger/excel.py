"""小鹿记账 Excel 模板。只交换业务数据，成员身份和访问凭据不经过文件。"""

import datetime
import io
import json
from collections import Counter
from decimal import Decimal
from uuid import NAMESPACE_URL, uuid5
from zipfile import ZipFile

try:
    from openpyxl import Workbook, load_workbook
    from openpyxl.styles import Font, PatternFill
    from openpyxl.utils import get_column_letter
    from openpyxl.utils.exceptions import IllegalCharacterError
    from openpyxl.xml import DEFUSEDXML
except ImportError:
    DEFUSEDXML = False

from . import catalog
from ..validation import Failure


MIME = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
MAX_BYTES = 8 * 1024 * 1024
MAX_ROWS = 20000
SHEETS = {
    "catalog": ("自定义设置", "scope path icon", "类型 名称 图标"),
    "books": ("账本", "id name icon primary archived", "编号 账本名称 图标 主账本 已归档"),
    "accounts": ("资产账户", "id name kind opening included archived", "编号 账户名称 账户类型 期初（元） 计入汇总 已归档"),
    "entries": ("收支流水", "id date kind amount category note author bookId accountId historical",
                "编号 日期 收支 金额（元） 分类 备注 原记账人 账本名称 账户名称 历史一级支出"),
    "budgets": ("预算", "id period category amount bookId", "编号 周期 分类 预算（元） 账本名称"),
    "movements": ("转账与调账", "id date kind amount note accountId toAccountId",
                  "编号 日期 类型 金额（元） 备注 账户名称 转入账户名称"),
}
NAMES = {"account": "账户类型", "income": "收入", "expense": "支出", "transfer": "转账", "adjustment": "调账"}
FLAGS = ("primary", "included", "archived")


def display(resource, key, value):
    if key == "splits":
        if not value:
            return None
        return json.dumps([[part["category"], str(Decimal(part["amount"]) / 100)] for part in value],
                          ensure_ascii=False, separators=(",", ":"))
    if key in FLAGS:
        return "是" if value else "否"
    if key in ("amount", "opening"):
        return Decimal(value) / 100
    if resource == "accounts" and key == "kind":
        return catalog.KINDS.get(value, value.removeprefix("custom:"))
    if key in ("kind", "scope"):
        return NAMES[value]
    return value


def references(snapshot):
    books = {item["id"]: item["name"] for item in snapshot["books"]}
    accounts = {item["id"]: item["name"] for item in snapshot["accounts"]}
    return {"bookId": books, "accountId": accounts, "toAccountId": accounts}


def export(snapshot):
    if not DEFUSEDXML:
        raise Failure(503, "请安装 Excel 服务依赖")
    # 文件内的图标与分类同行，包含只更换了图标的内置项。
    icons = snapshot.get("catalogIcons", {})
    settings = [dict(row, icon=icons.get(row["scope"], {}).get(row["path"], "")) for row in snapshot.get("catalog", [])]
    for scope, overrides in icons.items():
        settings.extend(dict(scope=scope, path=path, icon=icon) for path, icon in overrides.items()
                        if path in catalog.DEFAULTS[scope])
    parents = {row["path"].split(catalog.SEPARATOR)[0] for row in settings
               if row["scope"] == "expense" and catalog.SEPARATOR in row["path"]}
    snapshot = dict(snapshot, catalog=settings)
    if sum(len(snapshot.get(key, [])) for key in SHEETS) > MAX_ROWS:
        raise Failure(413, "数据超过导出上限")
    names = references(snapshot)
    book = Workbook()
    book.remove(book.active)
    for resource, (title, fields, headers) in SHEETS.items():
        if resource == "entries" and any(row.get("splits") for row in snapshot["entries"]):
            fields += " splits"
            headers += " 分类拆分（元）"
        sheet = book.create_sheet(title)
        sheet.freeze_panes = "B2"
        sheet.append(headers.split())
        for cell, key in zip(sheet[1], fields.split()):
            cell.font = Font(bold=True, color="FFFFFF")
            cell.fill = PatternFill("solid", fgColor="284E56")
            sheet.column_dimensions[get_column_letter(cell.column)].width = 40 if key.endswith("Id") or key in ("id", "note") else 20
        for index, row in enumerate(snapshot.get(resource, []), 2):
            for column, key in enumerate(fields.split(), 1):
                value = display(resource, key, row.get(key))
                if key == "historical":
                    paths = [part["category"] for part in row.get("splits", [row])]
                    value = "是" if row["kind"] == "expense" and parents.intersection(paths) else None
                if key in names and value is not None:
                    value = names[key][value]
                try:
                    cell = sheet.cell(index, column, value)
                except IllegalCharacterError as exc:
                    raise Failure(422, f"{title}第{index}行有 Excel 不支持的控制字符") from exc
                if isinstance(value, str):
                    # 等号开头的备注和 Excel 错误字面量也必须写为普通文本。
                    cell.data_type = "s"
                if key in ("amount", "opening"):
                    cell.number_format = "#,##0.00"
        sheet.auto_filter.ref = sheet.dimensions
    output = io.BytesIO()
    book.save(output)
    data = output.getvalue()
    check_archive(data)
    return data


def check_archive(data):
    with ZipFile(io.BytesIO(data)) as archive:
        items = archive.infolist()
        if (len(data) > MAX_BYTES or len(items) > 100
                or sum(item.file_size for item in items) > 32 * 1024 * 1024):
            raise Failure(413, "Excel 文件过大")
        if any(item.filename.endswith(".bin") or item.flag_bits & 1 for item in items):
            raise Failure(400, "不支持宏或加密文件")


def parse(resource, key, value):
    if key == "splits":
        if value is None:
            return None
        if not isinstance(value, str):
            raise ValueError()
        parts = json.loads(value, parse_float=str)
        if not isinstance(parts, list) or not parts or not all(
                isinstance(part, list) and len(part) == 2 and isinstance(part[0], str) for part in parts):
            raise ValueError()
        return [dict(category=path, amount=parse(resource, "amount", money)) for path, money in parts]
    if key == "historical":
        return {None: False, "是": True, "否": False}[value]
    if resource == "catalog" and key == "icon" and value is None:
        return ""
    if key in ("amount", "opening"):
        if type(value) not in (int, float, str) or len(str(value)) > 32:
            raise ValueError()
        money = Decimal(str(value))
        if not money.is_finite() or money.copy_abs() >= 10**10 or money.as_tuple().exponent < -20:
            raise ValueError()
        if len(money.as_tuple().digits) > 20:
            raise ValueError()
        cents = money * 100
        if cents != cents.to_integral_value():
            raise ValueError()
        return int(cents)
    if key == "date" and isinstance(value, datetime.datetime) and value.time() == datetime.time():
        return value.date().isoformat()
    if key == "period" and type(value) is int:
        return str(value)
    if value is None:
        if key in ("note", "category", "author"):
            return ""
        if key in ("id", "accountId", "toAccountId"):
            return None
    if not isinstance(value, str):
        raise ValueError()
    if key in FLAGS:
        return {"是": True, "否": False}[value]
    if resource == "accounts" and key == "kind":
        return {v: k for k, v in catalog.KINDS.items()}.get(value, "custom:" + value)
    if key in ("kind", "scope"):
        return {v: k for k, v in NAMES.items()}[value]
    return value


def load(data):
    if not DEFUSEDXML:
        raise Failure(503, "请安装 Excel 服务依赖")
    try:
        check_archive(data)
        with io.BytesIO(data) as source:
            book = load_workbook(source, read_only=True, keep_links=False)
            try:
                return read_sheets(book)
            finally:
                book.close()
    except Failure:
        raise
    except Exception as exc:
        raise Failure(400, "请使用小鹿记账导出的 Excel 模板") from exc


def read_sheets(book):
    if set(book.sheetnames) != {spec[0] for spec in SHEETS.values()}:
        raise ValueError()
    result = {}
    count = 0
    legacy = False
    for key, (title, fields, headers) in SHEETS.items():
        sheet = book[title]
        sheet.reset_dimensions()
        rows = sheet.iter_rows()
        header = [cell.value for cell in next(rows)]
        if key == "catalog":
            legacy = header == headers.split()[:-1]
        if legacy and key in ("catalog", "entries"):
            fields, headers = fields.rsplit(" ", 1)[0], headers.rsplit(" ", 1)[0]
        if key == "entries" and not legacy and header == headers.split() + ["分类拆分（元）"]:
            fields += " splits"
            headers += " 分类拆分（元）"
        if header != headers.split():
            raise ValueError()
        records = result[key] = []
        for index, cells in enumerate(rows, 2):
            count += 1
            if count > MAX_ROWS:
                raise Failure(413, "Excel 行数超限")
            if all(cell.value is None for cell in cells):
                continue
            if len(cells) > len(fields.split()) or any(cell.data_type in ("f", "e") for cell in cells):
                raise Failure(400, f"{title}第{index}行含公式、错误或多余列")
            values = [cell.value for cell in cells] + [None] * len(fields.split())
            try:
                record = {field: parse(key, field, value) for field, value in zip(fields.split(), values)}
                if record.get("splits") is None:
                    record.pop("splits", None)
                records.append(record)
            except (ArithmeticError, KeyError, ValueError) as exc:
                raise Failure(400, f"{title}第{index}行格式有误") from exc
    if legacy:
        # 旧文件与旧库走相同的收入重命名规则，保留可供重导核对的原流水标识。
        income = [row for row in result["catalog"] if row["scope"] == "income"]
        entries = [row for row in result["entries"] if row["kind"] == "income"]
        mapping = catalog.income_names([row["path"] for row in income] + [row["category"] for row in entries])
        for row in income:
            row["path"] = mapping.get(row["path"], row["path"])
        for row in entries:
            row["category"] = mapping.get(row["category"], row["category"])
        for row in result["entries"]:
            row["historical"] = row["id"] is not None
    resolve_rows(result)
    return result


def resolve_rows(data):
    # 表中按名称关联，用户新增行可以留空编号。同内容按出现次数区分，重导同一批不会翻倍。
    for resource, rows in data.items():
        if resource == "catalog":
            continue
        seen = Counter()
        for row in rows:
            if row["id"] is None:
                if row.get("historical"):
                    raise Failure(422, "新增支出请选择二级分类")
                fields = {k: v for k, v in row.items() if k not in ("id", "author", "historical")}
                key = json.dumps([resource, fields], sort_keys=True)
                seen[key] += 1
                row["id"] = str(uuid5(NAMESPACE_URL, f"xiaolu:{key}:{seen[key]}"))
        if len({row["id"].lower() for row in rows}) != len(rows):
            raise Failure(400, "文件内编号重复")

    names = {field: {name: uid for uid, name in values.items()} for field, values in references(data).items()}
    for resource in ("entries", "movements", "budgets"):
        for row in data[resource]:
            for field, mapping in names.items():
                if row.get(field) is not None:
                    row[field] = mapping.get(row[field])
                    if row[field] is None:
                        raise Failure(422, "请核对关联的账本或账户名称")
