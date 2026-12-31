"""待办计划按自然日展开。只持久化已处理的期次，历史不随计划编辑而改变。"""

import calendar
import datetime as dt
import json
from uuid import uuid4

from .changes import record_deletion
from .ledger import catalog, records
from .spaces.identity import Member
from .validation import Failure, field, flag, identifier


def upgrade(db):
    db.execute("""CREATE TABLE IF NOT EXISTS todo_plans (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, revision INTEGER NOT NULL DEFAULT 1, spec TEXT NOT NULL,
        state TEXT NOT NULL DEFAULT 'active', cutoff TEXT, gaps TEXT NOT NULL DEFAULT '[]',
        PRIMARY KEY(family,id))""")
    # 计划和流水均可独立删除。保留原标识，历史页可区分从未记账和流水已删除。
    db.execute("""CREATE TABLE IF NOT EXISTS todo_results (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        planId TEXT NOT NULL, due TEXT NOT NULL, title TEXT NOT NULL, action TEXT NOT NULL,
        finishedAt INTEGER NOT NULL, member TEXT NOT NULL, entryId TEXT, request TEXT NOT NULL,
        PRIMARY KEY(family,planId,due), UNIQUE(family,request), UNIQUE(family,entryId))""")


def snapshot(db, family):
    plans = [dict(id=row["id"], revision=row["revision"], spec=json.loads(row["spec"]),
                  state=row["state"], cutoff=row["cutoff"], gaps=json.loads(row["gaps"]))
             for row in db.execute("SELECT * FROM todo_plans WHERE family=? ORDER BY rowid", (family,))]
    rows = db.execute("""SELECT r.planId,r.due,r.title,r.action,r.finishedAt,r.entryId,r.request,
                                coalesce(m.name,'已退出成员') AS author
                         FROM todo_results r LEFT JOIN members m ON m.family=r.family AND m.id=r.member
                         WHERE r.family=? ORDER BY r.finishedAt DESC,r.rowid DESC""", (family,))
    results, reopened = [], []
    for row in rows:
        if row["action"] == "undo":
            reopened.append({key: row[key] for key in ("planId", "due", "request", "entryId")})
        else:
            results.append(dict(row))
    data = dict(plans=plans, results=results)
    if reopened:
        data["reopened"] = reopened
    return {"todos": data} if plans or results else {}


def day(data, key):
    value = field(data, key, 10)
    date = dt.date.fromisoformat(value)
    if date.isoformat() != value or not 1900 <= date.year <= 9999:
        raise Failure(400, "请检查待办日期")
    return value


def number(data, key, low, high):
    value = data.get(key)
    if type(value) is not int or not low <= value <= high:
        raise Failure(400, "请检查待办周期和提醒时间")
    return value


def expense(db, family, data):
    if not isinstance(data, dict):
        raise Failure(400, "请检查记账设置")
    book = identifier(data, "bookId")
    account = identifier(data, "accountId", optional=True)
    category = records.label(data, "category")
    records.active(db, family, "books", book)
    if account:
        records.active(db, family, "accounts", account)
    if not catalog.contains(db, family, "expense", category) or catalog.has_children(db, family, category):
        raise Failure(422, "请重新选择支出分类")
    values = dict(bookId=book, accountId=account, category=category)
    if data.get("amount") is not None:
        values["amount"] = records.amount(data)
    return values


def specification(db, family, data):
    if not isinstance(data, dict):
        raise Failure(400, "请检查待办内容")
    start = day(data, "start")
    unit = data.get("unit")
    step = number(data, "step", 1, 365)
    if unit not in ("once", "day", "week", "month", "year") or (unit == "once" and step != 1):
        raise Failure(400, "请检查重复方式")
    spec = dict(title=field(data, "title", 64), note=field(data, "note", 500, False),
                start=start, unit=unit, step=step)
    if data.get("end") is not None:
        spec["end"] = day(data, "end")
        if unit == "once" or spec["end"] < start:
            raise Failure(400, "请检查结束日期")
    if data.get("minute") is not None:
        spec["minute"] = number(data, "minute", 0, 1439)
        spec["advance"] = number(data, "advance", 0, 365)
    elif data.get("advance") is not None:
        raise Failure(400, "请设置提醒时间")
    if data.get("expense") is not None:
        spec["expense"] = expense(db, family, data["expense"])
    return spec


def scheduled(row, spec, due):
    if due < spec["start"] or due > spec.get("end", "9999-12-31"):
        return False
    if row["cutoff"] and due > row["cutoff"]:
        return False
    if any(gap["after"] < due < gap["before"] for gap in json.loads(row["gaps"])):
        return False
    first, current = map(dt.date.fromisoformat, (spec["start"], due))
    step, unit = spec["step"], spec["unit"]
    if unit == "once":
        return current == first
    if unit in ("day", "week"):
        return (current - first).days % (step * (7 if unit == "week" else 1)) == 0
    # 始终取首次日期的日号，二月截短不改变三月的锚点。
    months = (current.year - first.year) * 12 + current.month - first.month
    last = calendar.monthrange(current.year, current.month)[1]
    return months % (step * (12 if unit == "year" else 1)) == 0 and current.day == min(first.day, last)


def period_state(db, family, row, body):
    due = day(body, "due")
    request = identifier(body, "request").lower()
    spec = json.loads(row["spec"])
    if not scheduled(row, spec, due) or db.execute(
            "SELECT 1 FROM todo_results WHERE family=? AND request=?", (family, request)).fetchone():
        raise Failure(409, "本期待办已经处理或计划已变更")
    result = db.execute("""SELECT r.action,r.request,r.entryId,e.revision AS entryRevision
                           FROM todo_results r LEFT JOIN entries e ON r.family=e.family AND r.entryId=e.id
                           WHERE r.family=? AND r.planId=? AND r.due=?""", (family, row["id"], due)).fetchone()
    return due, request, spec, result


def check_link(result, body):
    # 仅接受核对时看到的关联流水，不能由调用者指定任意账目进行删除。
    revision = body.get("entryRevision")
    if (type(revision) is not int or revision != result["entryRevision"]
            or result["entryId"] != body.get("entryId")):
        raise Failure(409, "关联账目已变化，请重新核对")


def undo(db, member, row, body):
    family, uid = member.family, row["id"]
    due, request, _, result = period_state(db, family, row, body)
    if (not result or result["action"] == "undo"
            or result["request"] != identifier(body, "original").lower()):
        raise Failure(409, "处理记录已变化，请刷新核对")
    remove = flag(body, "removeEntry", False)
    entry_id = None
    if result["entryRevision"] is not None:
        check_link(result, body)
        if remove:
            records.write(db, member, "DELETE", "entries", result["entryId"], {},
                            f'"{result["entryRevision"]}"')
        else:
            entry_id = result["entryId"]
    elif remove or body.get("entryId") is not None or body.get("entryRevision") is not None:
        raise Failure(409, "关联账目已删除，请刷新核对")
    # 复用期次唯一键保留撤销凭据，推进版本使撤销前滞留的完成请求失效。
    db.execute("""UPDATE todo_results SET action='undo',entryId=?,request=?,member=?,finishedAt=unixepoch()
                  WHERE family=? AND planId=? AND due=?""", (entry_id, request, member.id, family, uid, due))
    db.execute("UPDATE todo_plans SET revision=revision+1 WHERE family=? AND id=?", (family, uid))


def finish(db, member, row, body):
    family, uid = member.family, row["id"]
    due, request, spec, result = period_state(db, family, row, body)
    action, entry_id = body["action"], None
    if result:
        if result["action"] != "undo":
            raise Failure(409, "本期待办已经处理")
        if result["entryRevision"] is not None:
            if action != "reuse" or body.get("expense") is not None:
                raise Failure(409, "已有保留账目，请核对后完成")
            check_link(result, body)
            entry_id = result["entryId"]
        db.execute("DELETE FROM todo_results WHERE family=? AND planId=? AND due=?", (family, uid, due))
    if action == "reuse":
        if not entry_id:
            raise Failure(409, "保留的账目已不存在")
        action = "record"
    elif action == "record":
        if "expense" not in spec:
            raise Failure(400, "普通待办不能直接记账")
        values = expense(db, family, body.get("expense"))
        entry_id = str(uuid4())
        values.update(id=entry_id, kind="expense", date=day(body, "date"),
                      note=field(body, "note", 500, False) or spec["title"])
        records.write(db, member, "POST", "entries", entry_id, values, None)
    elif body.get("expense") is not None:
        raise Failure(400, "未选择记账")
    db.execute("""INSERT INTO todo_results(family,planId,due,title,action,finishedAt,member,entryId,request)
                  VALUES (?,?,?,?,?,unixepoch(),?,?,?)""",
               (family, uid, due, spec["title"], action, member.id, entry_id, request))


def lifecycle(row, action, body):
    state, cutoff, gaps = row["state"], row["cutoff"], json.loads(row["gaps"])
    today = day(body, "today")
    if json.loads(row["spec"])["unit"] == "once" or state == "ended":
        raise Failure(409, "计划不再重复")
    if action == "end":
        return "ended", cutoff or today, gaps
    if state == "active" and action == "pause" and (not gaps or today >= gaps[-1]["before"]):
        return "paused", today, gaps
    if state == "paused" and action == "resume" and today >= cutoff:
        # 暂停当天已到期的任务仍可补办，恢复当天起重新按原计划计算。
        if today > cutoff:
            gaps.append(dict(after=cutoff, before=today))
        return "active", None, gaps
    raise Failure(409, "请核对计划状态和本机日期")


def change(db, member: Member, body, if_match):
    family = member.family
    uid = identifier(body, "id").lower()
    action = body.get("action")
    row = db.execute("SELECT * FROM todo_plans WHERE family=? AND id=?", (family, uid)).fetchone()
    if action == "create":
        if row or db.execute("SELECT 1 FROM deleted_resources WHERE family=? AND resource='todo_plans' AND id=?",
                             (family, uid)).fetchone():
            raise Failure(409, "计划已存在或已删除")
        spec = specification(db, family, body.get("spec"))
        db.execute("INSERT INTO todo_plans(family,id,spec) VALUES (?,?,?)", (family, uid, json.dumps(spec)))
        return
    if not row or if_match != f'"{row["revision"]}"':
        raise Failure(409, "待办已变化，请刷新核对")
    if action == "undo":
        undo(db, member, row, body)
    elif action in ("complete", "record", "skip", "reuse"):
        finish(db, member, row, body)
    elif action == "delete":
        db.execute("DELETE FROM todo_results WHERE family=? AND planId=? AND action='undo'", (family, uid))
        record_deletion(db, family, "todo_plans", uid)
    elif action == "edit" and row["state"] == "active":
        spec = specification(db, family, body.get("spec"))
        db.execute("UPDATE todo_plans SET spec=?,revision=revision+1 WHERE family=? AND id=?",
                   (json.dumps(spec), family, uid))
    elif action in ("pause", "resume", "end"):
        state, cutoff, gaps = lifecycle(row, action, body)
        db.execute("""UPDATE todo_plans SET state=?,cutoff=?,gaps=?,revision=revision+1
                      WHERE family=? AND id=?""", (state, cutoff, json.dumps(gaps), family, uid))
    else:
        raise Failure(400, "请检查待办操作")
