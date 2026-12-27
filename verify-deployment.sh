#!/bin/sh
# Isolated Compose project, no published ports. Requires Docker Compose v2.24.4+.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
export DOMAIN=localhost LEDGER_CREATE_KEY="" COMPOSE_PROJECT_NAME="ledgercheck$(date +%s)$$"
export COMPOSE_FILE="$PWD/compose.yaml:$tmp/test.yaml"
cat > "$tmp/test.yaml" <<'YAML'
services:
  proxy:
    ports: !override
      []
  restored:
    build: .
    volumes:
      - recovery:/data
volumes:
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
import http.client, ssl, socket, os, json
ctx = ssl.create_default_context(cadata=os.environ["CA"])
def request(path, data=None, token=""):
    conn = http.client.HTTPSConnection("localhost", context=ctx, timeout=5)
    conn.sock = ctx.wrap_socket(socket.create_connection(("proxy",443),timeout=5),server_hostname="localhost")
    conn.request("POST" if data else "GET", "/api/"+path, json.dumps(data) if data else None,
                 {"Content-Type":"application/json","Authorization":"Bearer "+token})
    res = conn.getresponse()
    assert res.status == 200, (res.status, res.read()[:300])
    return json.load(res)
assert request("health")["status"] == "ok"
token = request("create", {"name":"测试成员"})["token"]
request("entries", {"id":"e224aa59-4e0a-41f2-b131-7ac703170f8b","amount":1234,"kind":"expense","category":"早餐","date":"2026-01-01","note":"恢复测试"}, token)
PYTHON
backup=$(./backup.sh)
docker compose run --build --rm -T restored python -c '
import os, sqlite3, shutil, sys
path = os.environ["DB_PATH"]
with open(path, "xb") as f:
    shutil.copyfileobj(sys.stdin.buffer, f)
db = sqlite3.connect(path)
assert db.execute("pragma integrity_check").fetchall() == [("ok",)]
assert db.execute("select amount, note, author from entries").fetchall() == [(1234, "恢复测试", "测试成员")]
print("PASS: HTTPS, online backup and recovery to a separate volume")
' < "$backup"
