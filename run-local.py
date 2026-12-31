"""为本机 iOS 模拟器启动独立的家庭账本。"""

import argparse
import errno
import hashlib
import os
import signal
import sqlite3
from pathlib import Path

from backend.server import make_server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=17823, help="监听端口，默认 17823，传 0 自动分配")
    port = parser.parse_args().port
    if not 0 <= port <= 65535:
        parser.error("端口应在 0 到 65535 之间")
    if not hasattr(hashlib, "scrypt"):
        parser.error("此 Python 缺少邀请码验证能力，请使用 Python 3.12 运行")

    # 固定使用仓库内的开发库，避免继承生产数据库路径或挂载限制。
    os.umask(0o077)
    database = Path(__file__).resolve().with_name("local.sqlite3")
    if database.is_symlink():
        parser.error("本地账本不能是符号链接")
    os.environ["DB_PATH"] = str(database)
    os.environ.pop("LEDGER_REQUIRE_EXISTING", None)

    try:
        signal.signal(signal.SIGTERM, signal.default_int_handler)
        with make_server("127.0.0.1", port) as service:
            print(f"小鹿记账已启动，模拟器地址为 http://127.0.0.1:{service.server_port}", flush=True)
            print(f"账本保存在 {database}，按 Ctrl+C 停止服务。", flush=True)
            service.serve_forever()
    except KeyboardInterrupt:
        print("本地服务已停止，账本数据已保留。")
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            raise SystemExit(f"端口 {port} 已被占用，请检查现有服务或用 --port 指定其他端口。")
        raise SystemExit(f"本地服务无法启动，请检查端口和目录权限（错误码 {error.errno}）。")
    except (sqlite3.Error, RuntimeError):
        raise SystemExit("本地账本初始化失败，请检查 local.sqlite3 的版本、完整性和读写权限。")


if __name__ == "__main__":
    main()
