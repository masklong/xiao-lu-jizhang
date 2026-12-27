"""Family ledger. Run behind a TLS proxy with request rate limits."""
import datetime
import hashlib
import json
import os
import re
import secrets
import sqlite3
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import BoundedSemaphore
from urllib.parse import urlsplit
from uuid import UUID

SCHEMA = """
CREATE TABLE IF NOT EXISTS families (
  selector TEXT PRIMARY KEY, salt BLOB NOT NULL, verifier BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS members (
  digest BLOB PRIMARY KEY, family TEXT NOT NULL REFERENCES families(selector),
  name TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS entries (
  family TEXT NOT NULL REFERENCES families(selector), id TEXT NOT NULL,
  amount INTEGER NOT NULL CHECK(amount > 0), kind TEXT NOT NULL,
  category TEXT NOT NULL, date TEXT NOT NULL, note TEXT NOT NULL,
  author TEXT NOT NULL, PRIMARY KEY(family, id)
);
CREATE INDEX IF NOT EXISTS by_date ON entries(family, date DESC);
"""
FIELDS = "id,amount,kind,category,date,note,author"
slots = BoundedSemaphore(2)


def connect():
    db = sqlite3.connect(os.getenv("DB_PATH", "ledger.sqlite3"), timeout=10)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys=ON")
    return db


class Failure(Exception):
    pass


def field(body, key, limit, required=True):
    value = body.get(key, None if required else "")
    if not isinstance(value, str) or len(value) > limit or (required and not value.strip()):
        raise Failure(400, "请检查输入内容")
    value.encode("utf-8")
    return value.strip()


def verifier(code, salt):
    if not slots.acquire(blocking=False):
        raise Failure(429, "请稍后重试")
    try:
        return hashlib.scrypt(code.encode(), salt=salt, n=16384, r=8, p=1)
    finally:
        slots.release()


def digest(token):
    return hashlib.sha256(token.encode()).digest()


def register(db, body, create):
    name = field(body, "name", 32)
    if create:
        code = secrets.token_hex(10).upper()
        selector, salt = code[:8], secrets.token_bytes(16)
        db.execute("INSERT INTO families VALUES (?,?,?)",
                   (selector, salt, verifier(code, salt)))
    else:
        code = field(body, "code", 40).upper()
        selector = code[:8]
        row = db.execute("SELECT * FROM families WHERE selector=?", (selector,)).fetchone()
        if not row or not secrets.compare_digest(verifier(code, row["salt"]), row["verifier"]):
            raise Failure(403, "邀请码无效")
    token = secrets.token_urlsafe(32)
    db.execute("INSERT INTO members VALUES (?,?,?)", (digest(token), selector, name))
    return {"token": token, "code": code}


def entry_values(body):
    uid = field(body, "id", 36)
    amount, kind = body.get("amount"), body.get("kind")
    date = field(body, "date", 10)
    if (str(UUID(uid)) != uid.lower() or type(amount) is not int
            or not 1 <= amount <= 999999999999 or kind not in ("expense", "income")
            or datetime.date.fromisoformat(date).isoformat() != date):
        raise Failure(400, "请检查金额、日期和类型")
    return uid, amount, kind, field(body, "category", 32), date, field(body, "note", 500, False)


def route(db, method, path, auth, body):
    if method == "GET" and path in ("/health", "/api/health"):
        return {"status": "ok"}
    if method == "POST" and path in ("/api/create", "/api/join"):
        return register(db, body, path == "/api/create")
    if not auth.startswith("Bearer "):
        raise Failure(401, "请重新加入家庭")
    member = db.execute("SELECT * FROM members WHERE digest=?", (digest(auth[7:]),)).fetchone()
    if not member:
        raise Failure(401, "请重新加入家庭")
    family = member["family"]
    if path == "/api/entries" and method == "GET":
        return [dict(row) for row in db.execute(
            f"SELECT {FIELDS} FROM entries WHERE family=? ORDER BY date DESC,rowid DESC",
            (family,))]
    if path == "/api/entries" and method == "POST":
        values = entry_values(body)
        uid = values[0]
        try:
            db.execute("INSERT INTO entries VALUES (?,?,?,?,?,?,?,?)",
                       (family, *values, member["name"]))
        except sqlite3.IntegrityError:
            raise Failure(409, "此账目已存在，请刷新")
    elif re.fullmatch(r"/api/entries/[0-9a-fA-F-]{36}", path) and method in ("PUT", "DELETE"):
        uid = path.split("/")[-1]
        if method == "DELETE":
            if not db.execute("DELETE FROM entries WHERE family=? AND id=?", (family, uid)).rowcount:
                raise Failure(404, "账目不存在")
            return {}
        values = entry_values(body)
        if values[0] != uid:
            raise Failure(400, "账目标识不一致")
        if not db.execute("""UPDATE entries SET amount=?,kind=?,category=?,date=?,note=?
                             WHERE family=? AND id=?""", (*values[1:], family, uid)).rowcount:
            raise Failure(404, "账目不存在")
    else:
        raise Failure(404, "接口不存在")
    return dict(db.execute(f"SELECT {FIELDS} FROM entries WHERE family=? AND id=?",
                           (family, uid)).fetchone())


class Handler(BaseHTTPRequestHandler):
    timeout = 10

    def handle_api(self):
        status = 200
        try:
            body = {}
            if self.command in ("POST", "PUT"):
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= 16384:
                    raise Failure(413, "请求长度无效")
                body = json.loads(self.rfile.read(size))
                if not isinstance(body, dict):
                    raise ValueError()
            with closing(connect()) as db, db:
                result = route(db, self.command, urlsplit(self.path).path,
                               self.headers.get("Authorization", ""), body)
        except Failure as exc:
            status, reason = exc.args
            result = {"error": reason}
        except (ValueError, RecursionError):
            status, result = 400, {"error": "请求格式有误"}
        except sqlite3.Error:
            status, result = 503, {"error": "数据库暂时不可用"}
        data = json.dumps(result, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = handle_api


def make_server(host="0.0.0.0", port=8000):
    with closing(connect()) as db:
        db.executescript(SCHEMA)
    return ThreadingHTTPServer((host, port), Handler)


if __name__ == "__main__":
    os.umask(0o077)
    with make_server() as server:
        server.serve_forever()
