#!/bin/bash
# 在隔离数据库上运行测试。额外参数（例如 -only-testing）传给 xcodebuild。
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
python="${PYTHON:-python3}"
if [[ -z "${PYTHON:-}" ]]; then
    if [[ -x ../.venv/bin/python ]]; then
        python="$(cd .. && pwd)/.venv/bin/python"
    elif command -v python3.12 >/dev/null; then
        python=python3.12
    fi
fi
simulator="${1:?请传入 iPhone 模拟器 UDID}"
shift
xcodegen generate
cd ..
exec "$python" - "$simulator" "$@" <<'PYTHON'
import hashlib
import http.client
import json
import asyncio
import os
import subprocess
import sys
import tempfile
import threading
from contextlib import closing
from uuid import UUID

from fastapi.responses import JSONResponse, Response
from backend.server import make_server


def add_probes(server):
    """故障仅在临时 ASGI 入口注入。实际记账仍完整通过生产应用。"""
    app = server.app

    async def probe(scope, receive, send):
        path = scope["path"]
        if path == "/probe/reconnect":
            server.offline.clear()
            return await Response(status_code=204)(scope, receive, send)
        if not path.startswith("/probe/api/"):
            return await app(scope, receive, send)
        path = path.removeprefix("/probe")
        scope = dict(scope, path=path, raw_path=path.encode())
        if path == "/api/create":
            server.offline.clear()
            server.read_steps = iter(("slow", "normal", "normal", "unavailable"))
        if path == "/api/workspace" and scope["method"] == "GET":
            step = next(server.read_steps, "normal")
            if step == "slow":
                async with asyncio.timeout(10):
                    while (await receive())["type"] != "http.disconnect":
                        pass
                return
            if step == "unavailable":
                server.offline.set()
            if server.offline.is_set():
                return await JSONResponse({"error": "数据库暂时不可用"}, 503)(scope, receive, send)

        async def delayed(message):
            if message["type"] == "http.response.start" and message["status"] == 200:
                # 提交成功后故意截断响应，使客户端只能通过只读回查确认结果。
                await asyncio.sleep(4)
                await send(message)
                raise ConnectionAbortedError()
            await send(message)

        lost = path == "/api/workspace/entries" and scope["method"] == "POST"
        await app(scope, receive, delayed if lost else send)

    server.server.config.app = probe


if not hasattr(hashlib, "scrypt"):
    sys.exit("请指定支持 scrypt 的 Python 3.12")
simulator = str(UUID(sys.argv[1])).upper()

# 服务构造完成即持有监听端口，不依赖子进程启动速度或临时文件轮询。
with tempfile.TemporaryDirectory() as folder:
    os.environ.update(DB_PATH=os.path.join(folder, "test.db"), LEDGER_REQUIRE_EXISTING="0")
    with make_server("127.0.0.1", 0) as server:
        server.offline = threading.Event()
        server.read_steps = iter(())
        add_probes(server)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            with closing(http.client.HTTPConnection(*server.server_address, timeout=10)) as client:
                client.request("GET", "/api/health")
                response = client.getresponse()
                if response.status != 200 or json.load(response) != {"status": "ok"}:
                    sys.exit("测试账本健康检查失败")
            print("临时账本已就绪，开始模拟器测试", flush=True)
            result = subprocess.run([
                "xcodebuild", "-scheme", "FamilyLedger", "-destination", f"platform=iOS Simulator,id={simulator}",
                "-derivedDataPath", f"DerivedData/Test-{simulator}", "-parallel-testing-enabled", "NO",
                f"LEDGER_SERVER=http://127.0.0.1:{server.server_port}", "LEDGER_TESTING=YES", "test", *sys.argv[2:]
            ], cwd="ios")
            sys.exit(result.returncode)
        finally:
            server.shutdown()
            worker.join()
PYTHON
