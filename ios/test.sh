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
import os
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import closing
from uuid import UUID

from backend.server import Handler, make_server


class RecoveryHandler(Handler):
    """仅供隔离验收的 /probe 路径。普通用例仍调用原处理器。"""

    def do_GET(self):
        if self.path == "/probe/api/workspace":
            self.path = "/api/workspace"
            step = next(self.server.read_steps, "normal")
            if step == "slow":
                # 首次请求保持未完成，等待设备取消，最多等待十秒。
                with self.connection:
                    self.connection.settimeout(10)
                    try:
                        self.connection.recv(1)
                    except OSError:
                        pass
                return
            if step == "unavailable":
                self.server.offline.set()
            if self.server.offline.is_set():
                data = json.dumps({"error": "数据库暂时不可用"}).encode()
                self.send_response(503)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
        return super().do_GET()

    def do_POST(self):
        # 回到前台可能触发多次状态变化。网络故障持续到测试显式恢复。
        if self.path == "/probe/reconnect":
            self.server.offline.clear()
            self.send_response(204)
            self.end_headers()
            return
        self.probe = self.path.startswith("/probe/api/")
        if self.probe:
            self.path = self.path.removeprefix("/probe")
        try:
            super().do_POST()
        except ConnectionAbortedError:
            if not self.probe:
                raise

    def read_body(self):
        body = super().read_body()
        if getattr(self, "probe", False) and self.path == "/api/create":
            self.server.offline.clear()
            self.server.read_steps = iter(("slow", "normal", "normal", "unavailable"))
        return body

    def send_response(self, code, message=None):
        if getattr(self, "probe", False) and self.path == "/api/workspace/entries" and code == 200:
            # 原写事务已提交，模拟延迟后响应丢失，不伪造成功数据。
            time.sleep(4)
            raise ConnectionAbortedError()
        return super().send_response(code, message)


if not hasattr(hashlib, "scrypt"):
    sys.exit("请指定支持 scrypt 的 Python 3.12")
simulator = str(UUID(sys.argv[1])).upper()

# 服务构造完成即持有监听端口，不依赖子进程启动速度或临时文件轮询。
with tempfile.TemporaryDirectory() as folder:
    os.environ.update(DB_PATH=os.path.join(folder, "test.db"), LEDGER_REQUIRE_EXISTING="0")
    with make_server("127.0.0.1", 0) as server:
        server.offline = threading.Event()
        server.read_steps = iter(())
        server.RequestHandlerClass = RecoveryHandler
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
