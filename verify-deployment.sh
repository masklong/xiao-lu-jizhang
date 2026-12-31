#!/bin/sh
# Isolated Compose project, no published ports. Requires Docker Compose v2.24.4+.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
export DOMAIN=localhost LEDGER_DATA_DIR="$tmp" COMPOSE_PROJECT_NAME="ledgercheck$(date +%s)$$"
export COMPOSE_FILE="$PWD/compose.yaml:$tmp/test.yaml"
cat > "$tmp/test.yaml" <<'YAML'
services:
  api:
    volumes: !override
      - isolated:/data
    environment:
      LEDGER_REQUIRE_EXISTING: "0"
  proxy:
    ports: !override
      []
    healthcheck:
      test: ["CMD-SHELL", "test -s /data/caddy/pki/authorities/local/root.crt"]
      interval: 1s
      timeout: 2s
      retries: 30
  restored:
    build: .
    volumes:
      - recovery:/data
volumes:
  isolated:
  recovery:
YAML
cleanup() {
    docker compose down --volumes
    if [ -n "${backup:-}" ]; then rm -f "$backup"; fi
    rm -f "$tmp/test.yaml" "$tmp/root.crt"
    rmdir "$tmp"
}
trap cleanup EXIT
docker compose up --build --wait --wait-timeout 90 api proxy
docker compose exec -T proxy cat /data/caddy/pki/authorities/local/root.crt > "$tmp/root.crt"
docker compose exec -T -e "CA=$(cat "$tmp/root.crt")" api python - <<'PYTHON'
import http.client, ssl, socket, os, json, time
from uuid import uuid4

ctx = ssl.create_default_context(cadata=os.environ["CA"])


def request(path, data=None, token="", version=None, access=None, method=None, expected=200):
    conn = http.client.HTTPSConnection("localhost", context=ctx, timeout=5)
    conn.sock = ctx.wrap_socket(socket.create_connection(("proxy",443),timeout=5),server_hostname="localhost")
    try:
        headers = {"Content-Type": "application/json", "Authorization": "Bearer " + token}
        if version is not None:
            headers["X-Workspace-Version"] = version
        if access:
            headers["X-Access-Version"] = access
        conn.request(method or ("POST" if data else "GET"), "/api/"+path, json.dumps(data) if data else None, headers)
        with conn.getresponse() as res:
            assert res.status == expected, (path, res.status)
            return json.load(res)
    finally:
        conn.close()


# 首次生成根证书后 Caddy 可能还没有监听 443。只重试首次探活的连接拒绝，
# 证书错误、响应不符和之后的所有业务请求仍立即失败。
deadline = time.monotonic() + 15
while True:
    try:
        assert request("health")["status"] == "ok"
        break
    except ConnectionRefusedError:
        if time.monotonic() >= deadline:
            raise
        time.sleep(0.25)
assert request("setup") == {"requiresCreateKey": False}
token = request("create", {"name":"测试成员"})["token"]
initial = request("workspace", token=token, version="full")["version"]
request("entries", {"id":"e224aa59-4e0a-41f2-b131-7ac703170f8b","amount":1234,"kind":"expense","category":"早餐","date":"2026-01-01","note":"恢复测试"}, token)
change = request("workspace", token=token, version=initial)
assert change["base"] == initial and change["entries"][0]["amount"] == 1234
version = change["version"]
assert request("workspace", token=token, version=version) == {"base": version, "version": version}

# 恢复时同时验证主账本、额外账本、账户余额、预算复制凭据及其外键关系。
book, account = str(uuid4()), str(uuid4())
request("workspace/books", dict(id=book, name="出游", icon="airplane"), token)
request("workspace/accounts", dict(id=account, name="钱包", kind="cash", opening=3000), token)
request("workspace/movements", dict(id=str(uuid4()), kind="adjustment", amount=-300, expectedBalance=3000,
                                    date="2026-01-02", accountId=account), token)
request("workspace/budgets", dict(id=str(uuid4()), bookId=book, period="2026-01", amount=10000), token)
request("workspace/budgets", dict(id=str(uuid4()), bookId=book, period="2026-01", category="餐饮", amount=2400), token)
request("workspace/budgets/copy", dict(id=str(uuid4()), bookId=book, sourcePeriod="2026-01", period="2026-02"), token)
snapshot = request("workspace", token=token)
assert len(snapshot["accounts"]) == 1 and len(snapshot["budgets"]) == 4 and len(snapshot["books"]) == 2

# 新建独立账号，撤销首台设备，再经代理上传超过普通 JSON 上限的测试副本。
login = dict(username="容器验收", password=str(uuid4()))
one, two = (request(path, login)["token"] for path in ("register", "login"))
other, = [d for d in request("account/devices", token=two)["devices"] if not d["current"]]
request("account/devices/" + other["id"], token=two, method="DELETE")
request("workspace", token=one, expected=401)
access = request("family", token=two)["access"]
version = request("workspace", token=two, version="full")["version"]
source = str(uuid4())
rows = [dict(id=str(uuid4()), bookId=source, kind="expense", amount=100, category="交通",
             note="测试"*150, date="2026-12-01") for _ in range(30)]
batch = dict(id=str(uuid4()), member=access["id"], version=version, access=access["version"],
             book=dict(id=source, name="副本", icon="book"), accounts=[], catalog=[], entries=rows, budgets=[])
receipt = request("copies", batch, two, access=access["version"])
assert receipt["expense"] == 3000 and request("copies/" + batch["id"], token=two) == receipt
revision = request("family", token=token)["profile"]["revision"]
invite = request("invite", dict(permissions=["todos"], revision=revision), token)
link = request("spaces/join", dict(code=invite["code"], id=str(uuid4()), name="受限成员"), two)
request("spaces/" + link["id"] + "/workspace", token=two, expected=403)
PYTHON
backup=$(./backup.sh)
docker compose run --build --rm -T restored python -c '
import os, sqlite3, shutil, sys
path = os.environ["DB_PATH"]
with open(path, "xb") as f:
    shutil.copyfileobj(sys.stdin.buffer, f)
db = sqlite3.connect(path)
assert db.execute("pragma integrity_check").fetchall() == [("ok",)]
assert db.execute("pragma user_version").fetchone() == (9,)
assert db.execute("select count(*) from sessions").fetchone() == (2,)
assert db.execute("select count(*) from users").fetchone() == (1,)
assert db.execute("select count(*) from copy_receipts").fetchone() == (1,)
assert db.execute("select count(*), sum(amount) from entries where author=?", ("容器验收",)).fetchone() == (30,3000)
assert db.execute("select permissions from grants join family_links using(member)").fetchone() == ("[\"todos\"]",)
assert db.execute("select changed_resource from families where selector in (select family from profiles) and workspace_version <> workspace_base").fetchall() == [("budgets",)]
assert db.execute("select amount, note, author from entries where author=?", ("测试成员",)).fetchall() == [(1234, "恢复测试", "测试成员")]
assert not db.execute("pragma foreign_key_check").fetchall()
assert db.execute("select isPrimary from books join entries on entries.bookId=books.id where author=?", ("测试成员",)).fetchone() == (1,)
assert db.execute("select opening+amount from accounts join movements on movements.accountId=accounts.id").fetchone() == (2700,)
assert db.execute("""select books.name,budgets.category,budgets.amount,budget_copies.period from budgets
    join books on budgets.bookId=books.id and budgets.family=books.family
    join budget_copies on budgets.copyId=budget_copies.id and budgets.family=budget_copies.family
    order by budgets.category""").fetchall() == [
        ("出游", "", 10000, "2026-02"), ("出游", "餐饮", 2400, "2026-02")]
db.close()
print("PASS: HTTPS, online backup and recovery of entries, accounts, budgets, permissions, device sessions and copy receipts")
' < "$backup"
