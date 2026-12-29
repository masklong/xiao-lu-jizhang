"""家庭小账 HTTP 服务。在 HTTPS 反向代理后运行。"""

import json
import os
import sqlite3
import sys
from collections import deque
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import BoundedSemaphore, Lock
from time import monotonic
from urllib.parse import urlsplit

if __package__:
    from . import ledger
else:
    import ledger


class LoginLimit:
    """私有单实例全局额度，不依赖客户端自报来源或代理转发的 IP。"""

    def __init__(self, capacity=60):
        self.capacity = capacity
        self.requests = deque()
        self.lock = Lock()

    def check(self):
        with self.lock:
            now = monotonic()
            while self.requests and self.requests[0] <= now - 60:
                self.requests.popleft()
            if len(self.requests) >= self.capacity:
                raise ledger.Failure(429, "操作频繁，请稍后再试")
            self.requests.append(now)


class LedgerServer(ThreadingHTTPServer):
    def __init__(self, address, path, create_key):
        self.path = path
        self.create_key = create_key
        self.logins = LoginLimit()
        self.workers = BoundedSemaphore(24)
        super().__init__(address, Handler)

    def process_request(self, request, client_address):
        # 先限制并发再分配线程，防止慢连接无限占用数据库连接和线程。
        if not self.workers.acquire(blocking=False):
            try:
                request.settimeout(1)
                request.sendall(b"HTTP/1.0 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n")
            finally:
                self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.workers.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.workers.release()

    def handle_error(self, request, client_address):
        print("请求异常", type(sys.exception()).__name__, file=sys.stderr)


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    server_version = "FamilyLedger"
    sys_version = ""

    def log_message(self, format, *args):
        # 默认日志会包含请求行及查询串。业务错误在下方仅记录方法和状态码。
        pass

    def read_body(self):
        if self.command not in ("POST", "PUT"):
            return {}
        lengths = self.headers.get_all("Content-Length", [])
        if len(lengths) != 1 or self.headers.get("Transfer-Encoding"):
            raise ledger.Failure(400, "请提供请求长度")
        size = int(lengths[0])
        if not 0 < size <= 16384:
            raise ledger.Failure(413, "请求长度无效")
        data = self.rfile.read(size)
        if len(data) != size:
            raise ValueError()
        body = json.loads(data.decode("utf-8"))
        if not isinstance(body, dict):
            raise ValueError()
        return body

    def handle_api(self):
        status = 200
        try:
            path = urlsplit(self.path).path
            if self.command == "POST" and path in ("/api/create", "/api/join", "/api/recover"):
                self.server.logins.check()
            body = self.read_body()
            with closing(ledger.connect(self.server.path)) as db, db:
                result = ledger.route(db, self.command, path, self.headers.get("Authorization", ""),
                                      body, self.headers.get("If-Match"), self.server.create_key,
                                      self.headers.get("X-Workspace-Version"))
        except ledger.Failure as exc:
            status, reason = exc.args
            result = {"error": reason}
        except (ValueError, RecursionError):
            status, result = 400, {"error": "请求格式有误"}
        except sqlite3.Error as exc:
            print("数据库异常", getattr(exc, "sqlite_errorname", type(exc).__name__), file=sys.stderr)
            status, result = 503, {"error": "数据库暂时不可用"}
        if status != 200:
            print("请求未完成", self.command, status, file=sys.stderr)
        data = json.dumps(result, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_DELETE = handle_api


def make_server(host="0.0.0.0", port=8000):
    path = os.getenv("DB_PATH", "ledger.sqlite3")
    ledger.initialize(path)
    return LedgerServer((host, port), path, os.getenv("LEDGER_CREATE_KEY", ""))


if __name__ == "__main__":
    os.umask(0o077)
    with make_server() as server:
        server.serve_forever()
