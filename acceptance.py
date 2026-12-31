"""Run against an isolated, temporary copy of the real HTTP service."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid
from urllib.request import Request, urlopen
from urllib.error import HTTPError

if __name__ == "__main__" and sys.argv[1:] == ["--serve"]:
    from backend.server import make_server

    with make_server("127.0.0.1", 0) as service:
        print(service.server_port, flush=True)
        service.serve_forever()
    sys.exit(0)

def call(method, path, token="", body=None, reject=(), revision=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    if revision is not None:
        headers["If-Match"] = f'"{revision}"'
    data = json.dumps(body).encode() if body is not None else None
    req = Request(base + path, data, headers, method=method)
    try:
        with urlopen(req, timeout=4) as response:
            assert not reject, (method, path, response.status)
            return json.load(response)
    except HTTPError as error:
        with error:
            if error.code not in reject:
                raise

def start(db):
    global base
    p = subprocess.Popen([sys.executable, __file__, "--serve"],
                         stdout=subprocess.PIPE, text=True,
                         env=dict(os.environ, DB_PATH=str(db), LEDGER_REQUIRE_EXISTING="1" if db.exists() else "0"))
    try:
        with p.stdout:
            port = int(p.stdout.readline())
        base = f"http://127.0.0.1:{port}/api"
        call("GET", "/health")
        assert db.exists()
        return p
    except BaseException:
        p.terminate()
        p.wait()
        raise

with tempfile.TemporaryDirectory() as folder:
    db = Path(folder) / "test.db"
    server = start(db)
    try:
        call("GET", "/entries", reject=(401,))
        a = call("POST", "/create", body={"name": "小林"})
        b = call("POST", "/join", body={"name": "小李", "code": a["code"]})
        c = call("POST", "/create", body={"name": "邻居"})
        row = dict(id=str(uuid.uuid4()).upper(), amount=1099, kind="expense",
                   category="餐饮", date="2024-02-29", note="早餐")
        path = "/entries/" + row["id"]
        for bad in [dict(amount=-1), dict(date="2025-02-29"), dict(amount=3.14)]:
            call("POST", "/entries", a["token"], row | bad, (400,422))
        saved = call("POST", "/entries", a["token"], row)
        assert saved["author"] == "小林" and saved["revision"] == 1
        assert call("GET", "/entries", b["token"]) == [saved]
        assert call("GET", "/entries", c["token"]) == []
        call("PUT", path, c["token"], row, (403,404))
        call("DELETE", path, c["token"], reject=(403,404))
        row.update(amount=1050)
        updated = call("PUT", path, a["token"], row, revision=saved["revision"])
        assert updated["revision"] == 2
        call("DELETE", path, b["token"], reject=(409,), revision=saved["revision"])

        # 旧版和新版读写同一个家庭，其他账本及资产数据只出现在新接口。
        book = dict(id=str(uuid.uuid4()), name="出行", icon="airplane")
        account = dict(id=str(uuid.uuid4()), name="零钱", kind="wallet", opening=5000)
        call("POST", "/workspace/books", a["token"], book)
        call("POST", "/workspace/accounts", b["token"], account)
        item = dict(row, id=str(uuid.uuid4()), bookId=book["id"], accountId=account["id"])
        call("POST", "/workspace/entries", a["token"], item)
        budget = dict(id=str(uuid.uuid4()), period="2024-02", bookId=book["id"], amount=30000)
        call("POST", "/workspace/budgets", a["token"], budget)
        copy = dict(id=str(uuid.uuid4()), bookId=book["id"], sourcePeriod="2024-02", period="2024-03")
        call("POST", "/workspace/budgets/copy", a["token"], copy)
        movement = dict(id=str(uuid.uuid4()), kind="adjustment", accountId=account["id"],
                        expectedBalance=3950, amount=-50, date="2024-02-29")
        snapshot = call("POST", "/workspace/movements", b["token"], movement)
        assert len(snapshot["entries"]) == 2
        assert snapshot["movements"][0]["amount"] == -50
        assert call("GET", "/workspace", a["token"]) == snapshot
        assert call("GET", "/workspace", c["token"])["accounts"] == []
        credentials = dict(username="个人", password=uuid.uuid4().hex)
        personal = call("POST", "/register", body=credentials)
        private_row = call("POST", "/entries", personal["token"], row)
        server.terminate()
        server.wait()
        # 独立盘挂载到新目录后启动新进程，原账号可登录，旧设备可独立退出。
        db = db.rename(Path(folder) / "reattached.db")
        server = start(db)
        signed_in = call("POST", "/login", body=credentials)
        assert call("GET", "/entries", signed_in["token"]) == [private_row]
        assert call("GET", "/entries", personal["token"]) == call("GET", "/entries", signed_in["token"])
        call("DELETE", "/session", personal["token"])
        call("GET", "/entries", personal["token"], reject=(401,))
        assert call("GET", "/workspace", b["token"]) == snapshot
        # 重启后丢失响应的重试只能确认原复制结果，不得复活已删除的预算。
        assert call("POST", "/workspace/budgets/copy", a["token"], copy) == snapshot
        copied, = [bgt for bgt in snapshot["budgets"] if bgt["period"] == copy["period"]]
        call("DELETE", "/workspace/budgets/" + copied["id"], b["token"], revision=copied["revision"])
        call("POST", "/workspace/budgets/copy", a["token"], copy, reject=(409,))
        assert len(call("GET", "/workspace", b["token"])["budgets"]) == 1
        assert call("GET", "/entries", b["token"]) == [updated]
        assert updated["amount"] == 1050
        call("DELETE", path, a["token"], revision=updated["revision"])
        assert call("GET", "/entries", b["token"]) == []
        # 重启后用恢复码取回原创建者，撤销旧令牌并移除第二个成员。
        restored = call("POST", "/recover", body={"recoveryCode": a["recoveryCode"]})
        call("GET", "/family", a["token"], reject=(401,))
        family = call("GET", "/family", restored["token"])
        guest, = [item for item in family["members"] if not item["owner"]]
        call("DELETE", "/members/" + guest["id"], restored["token"])
        call("GET", "/entries", b["token"], reject=(401,))
        call("DELETE", "/me", restored["token"])
        call("POST", "/recover", body={"recoveryCode": a["recoveryCode"]}, reject=(403,))
        print("PASS: shared books, assets, budgets, isolation, persistence, CRUD, conflicts and recovery")
    finally:
        server.terminate()
        server.wait()
