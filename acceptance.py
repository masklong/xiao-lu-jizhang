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

def call(method, path, token="", body=None, reject=()):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = json.dumps(body).encode() if body is not None else None
    req = Request(base + path, data, headers, method=method)
    try:
        with urlopen(req, timeout=4) as response:
            assert not reject, (method, path, response.status)
            return json.load(response)
    except HTTPError as error:
        if error.code not in reject:
            raise

def start(db):
    global base
    p = subprocess.Popen([sys.executable, __file__, "--serve"],
                         stdout=subprocess.PIPE, text=True,
                         env=dict(os.environ, DB_PATH=str(db)))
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
        assert saved["author"] == "小林"
        assert call("GET", "/entries", b["token"]) == [saved]
        assert call("GET", "/entries", c["token"]) == []
        call("PUT", path, c["token"], row, (403,404))
        call("DELETE", path, c["token"], reject=(403,404))
        row.update(amount=1050)
        call("PUT", path, a["token"], row)
        server.terminate()
        server.wait()
        server = start(db)
        assert call("GET", "/entries", b["token"])[0]["amount"] == 1050
        call("DELETE", path, a["token"])
        assert call("GET", "/entries", b["token"]) == []
        print("PASS: sharing, isolation, validation, persistence and CRUD")
    finally:
        server.terminate()
        server.wait()
