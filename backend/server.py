"""小鹿家庭 HTTP 服务。在 HTTPS 反向代理后运行。"""

import asyncio
import os
import re
import socket
import sqlite3
import sys
from collections import deque
from contextlib import closing
from threading import BoundedSemaphore, Event, Lock
from time import monotonic

import uvicorn
from fastapi import FastAPI, Request, Response
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import JSONResponse
from pydantic import TypeAdapter
from starlette.requests import ClientDisconnect

# 仓库以 backend.server 导入，容器和直接执行脚本时从同级包加载。
if __package__:
    from .xiaolu import database, routes
    from .xiaolu.ledger import excel
    from .xiaolu.validation import Failure
else:
    from xiaolu import database, routes
    from xiaolu.ledger import excel
    from xiaolu.validation import Failure


class LoginLimit:
    """私有单实例全局额度，不依赖客户端自报来源或代理转发的 IP。"""

    def __init__(self, capacity=60):
        self.capacity = capacity
        self.requests = deque()
        self.lock = Lock()

    def check(self, username=None):
        # 与登录相同的规范化。只保留最近一分钟已获准请求，单一账号超额不挤占其他人的名额。
        subject = username.strip().casefold() if isinstance(username, str) and len(username) <= 32 else None
        with self.lock:
            now = monotonic()
            while self.requests and self.requests[0][0] <= now - 60:
                self.requests.popleft()
            if subject and sum(key == subject for _, key in self.requests) >= 10:
                raise Failure(429, "此账号操作频繁，请稍后再试")
            if len(self.requests) >= self.capacity:
                raise Failure(429, "操作频繁，请稍后再试")
            self.requests.append((now, subject))


# 不把数字字符串、布尔值转换成金额。字段级规则由既有领域校验统一执行。
OBJECT = TypeAdapter(dict[str, object])
COPY_PATH = re.compile(r"/api/(?:spaces/[0-9a-f-]{36}/)?copies")
EXCEL_PATH = re.compile(r"/api/(?:spaces/[0-9a-f-]{36}/)?(excel(?:/preview|/import)?)")
PROTECTED_RESPONSE = re.compile(
    r"/api/(?:spaces/[0-9a-f-]{36}/)?(?:workspace|entries|todos|copies|excel|family|account/devices)(?:/.*)?")
NO_CACHE = {"Cache-Control": "no-store"}


async def read_body(request: Request, uploading: bool, copying=False):
    if request.method not in ("POST", "PUT"):
        return {}
    lengths = request.headers.getlist("content-length")
    if len(lengths) != 1 or "transfer-encoding" in request.headers:
        raise Failure(400, "请提供请求长度")
    size = int(lengths[0])
    limit = excel.MAX_BYTES if uploading else 16384
    if copying:
        limit = routes.copies.MAX_BYTES
    if not 0 < size <= limit:
        raise Failure(413, "请求长度无效")
    if uploading and request.headers.get("content-type", "").split(";")[0].strip().lower() != excel.MIME:
        raise Failure(400, "请上传 Excel 文件")
    async with asyncio.timeout(10):
        data = await request.body()
    if len(data) != size:
        raise Failure(400, "请求格式有误")
    return data if uploading else OBJECT.validate_json(data, strict=True)


class LedgerServer:
    """HTTP 端口在启动线程前绑定，命令行、容器和隔离验收共用同一 ASGI 服务。"""

    def __init__(self, address, path):
        self.path = path
        self.logins = LoginLimit()
        self.transfers = BoundedSemaphore(2)
        self.workers = BoundedSemaphore(24)
        self.stopped = Event()
        self.app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None, redirect_slashes=False)
        self.app.add_api_route("/{route:path}", self.handle_api, methods=["GET", "POST", "PUT", "DELETE"])
        self.socket = socket.create_server(address)
        self.server_address = self.socket.getsockname()
        self.server_port = self.server_address[1]
        self.server = uvicorn.Server(uvicorn.Config(
            self.app, access_log=False, log_config=None, log_level="critical", proxy_headers=False,
            lifespan="off", server_header=False, limit_concurrency=64, http="h11", ws="none",
        ))

    def serve_forever(self):
        try:
            self.server.run(sockets=[self.socket])
        finally:
            self.stopped.set()

    def shutdown(self):
        self.server.should_exit = True
        if not self.stopped.wait(15):
            raise RuntimeError("HTTP 服务未能及时停止")

    def server_close(self):
        self.socket.close()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.server_close()

    def exchange(self, db, path, auth, base, body, resource, version):
        # 解析前验证访问权限，解析期间释放数据库事务。实际合并重新核对身份和版本。
        if not self.transfers.acquire(blocking=False):
            raise Failure(503, "文件处理繁忙，请稍后重试")
        try:
            if resource == "excel":
                snapshot = routes.route(db, "GET", path, auth, {}, None, version=version)
                db.commit()
                document = excel.export(snapshot)
                routes.route(db, "GET", path, auth, {}, None, version=version, preflight=True)
                return document
            routes.route(db, "POST", path, auth, {}, None, version=version, preflight=True)
            db.commit()
            records = excel.load(body)
            return routes.route(db, "POST", path, auth, records, None, base, version)
        finally:
            self.transfers.release()

    def dispatch(self, method, path, headers, body, resource):
        # 连接、写锁、授权和提交在同一个工作线程，序列化全量响应也不占事件循环。
        auth = headers.get("authorization", "")
        base = headers.get("x-workspace-version")
        version = headers.get("x-access-version")
        with closing(database.connect(self.path)) as db:
            with db:
                if resource:
                    result = self.exchange(db, path, auth, base, body, resource, version)
                else:
                    result = routes.route(db, method, path, auth, body, headers.get("if-match"), base, version)
                # 管理权接收会更新自己的授权版本。以操作后的事务状态为准。
                guard = routes.response_version(db, path, auth) if PROTECTED_RESPONSE.fullmatch(path) else None
            if isinstance(result, bytes):
                response = Response(result, media_type=excel.MIME, headers=NO_CACHE)
            else:
                response = JSONResponse(result, headers=NO_CACHE)
            if guard:
                with db:
                    db.execute("BEGIN")
                    if routes.response_version(db, path, auth) != guard:
                        raise Failure(403, "授权已变化，请重新核对")
            return response

    async def handle_api(self, request: Request):
        method = request.method
        path = request.scope["path"]
        try:
            if not self.workers.acquire(blocking=False):
                raise Failure(503, "服务繁忙，请稍后重试")
            try:
                match = EXCEL_PATH.fullmatch(path)
                resource = match[1] if match else None
                if resource and method != ("GET" if resource == "excel" else "POST"):
                    raise Failure(404, "接口不存在")
                copying = method == "POST" and COPY_PATH.fullmatch(path) is not None
                if copying and not self.transfers.acquire(blocking=False):
                    raise Failure(503, "复制任务繁忙")
                try:
                    body = await read_body(request, bool(resource), copying)
                    if method == "POST" and path in routes.LOGIN_LIMIT_PATHS:
                        account = path in routes.ACCOUNT_PATHS or path == "/api/account/reset"
                        self.logins.check(body.get("username") if account else None)
                    return await run_in_threadpool(self.dispatch, method, path, request.headers, body, resource)
                finally:
                    if copying:
                        self.transfers.release()
            finally:
                self.workers.release()
        except Failure as exc:
            status, reason = exc.args
        except (ValueError, RecursionError, ClientDisconnect, TimeoutError):
            status, reason = 400, "请求格式有误"
        except sqlite3.Error as exc:
            print("数据库异常", getattr(exc, "sqlite_errorname", type(exc).__name__), file=sys.stderr)
            status, reason = 503, "数据库暂时不可用"
        except Exception as exc:
            # 不记录请求串、校验载荷或异常正文，避免泄露令牌和账目。
            print("请求异常", type(exc).__name__, file=sys.stderr)
            status, reason = 500, "服务暂时不可用"
        print("请求未完成", method, status, file=sys.stderr)
        return JSONResponse({"error": reason}, status_code=status, headers=NO_CACHE)


def make_server(host="0.0.0.0", port=8000):
    path = os.getenv("DB_PATH", "ledger.sqlite3")
    database.initialize(path, create=os.getenv("LEDGER_REQUIRE_EXISTING") != "1")
    return LedgerServer((host, port), path)


if __name__ == "__main__":
    os.umask(0o077)
    with make_server() as server:
        server.serve_forever()
