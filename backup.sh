#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
mkdir -p backups
file=$(mktemp backups/ledger-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX)
trap 'rm -f "$file"' EXIT
docker compose exec -T "${1:-api}" python -c '
import os, sqlite3, sys, tempfile, shutil
with tempfile.TemporaryDirectory() as tmp:
    db = sqlite3.connect("file:" + os.environ["DB_PATH"] + "?mode=ro", uri=True)
    path = tmp + "/copy.db"
    dest = sqlite3.connect(path)
    db.backup(dest)
    if dest.execute("pragma integrity_check").fetchall() != [("ok",)]:
        sys.exit("SQLite integrity check failed")
    dest.close()
    with open(path, "rb") as src:
        shutil.copyfileobj(src, sys.stdout.buffer)
' > "$file"
test -s "$file"
mv "$file" "$file.db"
echo "$file.db"
