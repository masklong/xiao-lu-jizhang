#!/bin/bash
# 在隔离数据库上运行测试。额外参数（例如 -only-testing）传给 xcodebuild。
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
python="${PYTHON:-python3}"
if [[ -z "${PYTHON:-}" ]] && command -v python3.12 >/dev/null; then python=python3.12; fi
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
from contextlib import closing
from uuid import UUID

from backend.server import make_server

if not hasattr(hashlib, "scrypt"):
    sys.exit("请指定支持 scrypt 的 Python 3.12")
simulator = str(UUID(sys.argv[1])).upper()

# 服务构造完成即持有监听端口，不依赖子进程启动速度或临时文件轮询。
with tempfile.TemporaryDirectory() as folder:
    os.environ.update(DB_PATH=os.path.join(folder, "test.db"), LEDGER_CREATE_KEY="")
    with make_server("127.0.0.1", 0) as server:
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
