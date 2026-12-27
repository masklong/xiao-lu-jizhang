#!/bin/bash
# 用本机随机端口、临时数据库和指定的模拟器执行 iOS 单测与界面流程。
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$DEVELOPER_DIR/usr/bin:$PATH"
python="${PYTHON:-python3}"
if [[ -z "${PYTHON:-}" ]] && command -v python3.12 >/dev/null; then python=python3.12; fi
"$python" -c 'import hashlib, sys; sys.exit(0 if hasattr(hashlib, "scrypt") else "请指定支持 scrypt 的 Python 3.12")'
simulator="${1:?请传入 iPhone 模拟器 UDID}"
shift
xcodegen generate
tmp="$(mktemp -d)"
cleanup() {
    if [[ -n "${service:-}" ]]; then
        kill "$service" 2>/dev/null || true
        wait "$service" 2>/dev/null || true
    fi
    rm -f "$tmp"/{test.db,test.db-journal,port}
    rmdir "$tmp"
}
trap cleanup EXIT
DB_PATH="$tmp/test.db" LEDGER_CREATE_KEY='' "$python" ../acceptance.py --serve > "$tmp/port" &
service=$!
for _ in {1..100}; do
    if [[ -s "$tmp/port" ]]; then break; fi
    kill -0 "$service" || exit 1
    sleep 0.1
done
read -r port < "$tmp/port"
[[ "$port" =~ ^[0-9]+$ ]]
base="http://127.0.0.1:$port"
curl -fsS --noproxy '*' "$base/api/health"
xcodebuild -scheme FamilyLedger -destination "platform=iOS Simulator,id=$simulator" \
    -derivedDataPath "DerivedData/Test-$simulator" -parallel-testing-enabled NO \
    LEDGER_SERVER="$base" LEDGER_TESTING=YES test "$@"
