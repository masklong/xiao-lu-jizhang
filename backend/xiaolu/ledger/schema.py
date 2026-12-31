"""家庭账本结构升级，调用者负责整个升级事务。"""

from uuid import uuid4


def create_primary(db, family, *, personal=False):
    # 新空间在创建事务中获得主账本，旧库升级仍沿用默认家庭账本。
    name, icon = ("个人账本", "person.fill") if personal else ("家庭账本", "house.fill")
    db.execute("""INSERT INTO books (family,id,name,icon,isPrimary,archived)
                  VALUES (?,?,?,?,1,0)""", (family, str(uuid4()), name, icon))


def upgrade(db):
    # 所有关联均包含家庭标识。同一个 UUID 可在不同家庭中独立存在。
    db.execute("""CREATE TABLE books (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, name TEXT NOT NULL, icon TEXT NOT NULL,
        archived INTEGER NOT NULL, isPrimary INTEGER NOT NULL DEFAULT 0,
        author_id TEXT REFERENCES members(id) ON DELETE SET NULL,
        revision INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(family,id),
        CHECK (NOT (isPrimary AND archived)))""")
    db.execute("CREATE UNIQUE INDEX one_primary ON books(family) WHERE isPrimary=1")
    db.execute("CREATE UNIQUE INDEX book_name ON books(family,name)")
    for family in db.execute("SELECT selector FROM families"):
        create_primary(db, family["selector"])

    db.execute("""CREATE TABLE accounts (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL,
        opening INTEGER NOT NULL, included INTEGER NOT NULL, archived INTEGER NOT NULL,
        author_id TEXT REFERENCES members(id) ON DELETE SET NULL,
        revision INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(family,id))""")
    db.execute("CREATE UNIQUE INDEX account_name ON accounts(family,name)")
    db.execute("""CREATE TABLE movements (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, kind TEXT NOT NULL, accountId TEXT NOT NULL, toAccountId TEXT,
        expectedBalance INTEGER,
        amount INTEGER NOT NULL CHECK(amount != 0), date TEXT NOT NULL, note TEXT NOT NULL,
        author_id TEXT REFERENCES members(id) ON DELETE SET NULL,
        revision INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(family,id),
        FOREIGN KEY(family,accountId) REFERENCES accounts(family,id),
        FOREIGN KEY(family,toAccountId) REFERENCES accounts(family,id))""")
    db.execute("CREATE INDEX movements_by_date ON movements(family,date DESC)")
    # 即使目标预算或账本已删除，也保留复制请求标识以识别迟到重试。
    db.execute("""CREATE TABLE budget_copies (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, bookId TEXT NOT NULL, sourcePeriod TEXT NOT NULL, period TEXT NOT NULL,
        itemCount INTEGER NOT NULL CHECK(itemCount > 0),
        author_id TEXT REFERENCES members(id) ON DELETE SET NULL,
        PRIMARY KEY(family,id))""")
    db.execute("""CREATE TABLE budgets (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, bookId TEXT NOT NULL, period TEXT NOT NULL, category TEXT NOT NULL,
        amount INTEGER NOT NULL CHECK(amount > 0), copyId TEXT,
        author_id TEXT REFERENCES members(id) ON DELETE SET NULL,
        revision INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(family,id),
        UNIQUE(family,bookId,period,category),
        FOREIGN KEY(family,copyId) REFERENCES budget_copies(family,id),
        FOREIGN KEY(family,bookId) REFERENCES books(family,id))""")

    # 原流水按家庭迁入各自的主账本，不推断资产账户；保留同日排序及现有修订号。
    db.execute("""CREATE TABLE entries_v2 (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, bookId TEXT NOT NULL, accountId TEXT,
        amount INTEGER NOT NULL CHECK(amount > 0), kind TEXT NOT NULL,
        category TEXT NOT NULL, date TEXT NOT NULL, note TEXT NOT NULL,
        author TEXT NOT NULL, author_id TEXT, revision INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY(family,id),
        FOREIGN KEY(family,bookId) REFERENCES books(family,id),
        FOREIGN KEY(family,accountId) REFERENCES accounts(family,id))""")
    db.execute("""INSERT INTO entries_v2
        (rowid,family,id,bookId,amount,kind,category,date,note,author,author_id,revision)
        SELECT e.rowid,e.family,e.id,b.id,e.amount,e.kind,e.category,e.date,e.note,e.author,
               e.author_id,e.revision
        FROM entries AS e JOIN books AS b ON e.family=b.family AND b.isPrimary=1""")
    if db.execute("SELECT (SELECT count(*) FROM entries) != (SELECT count(*) FROM entries_v2)").fetchone()[0]:
        raise RuntimeError("迁移前后流水数量不一致")
    db.execute("DROP TABLE entries")
    db.execute("ALTER TABLE entries_v2 RENAME TO entries")
    db.execute("CREATE INDEX by_date ON entries(family,date DESC)")

    # 已删除标识按资源类型隔离，不允许断线重试复活数据。
    db.execute("""CREATE TABLE deleted_resources (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        resource TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(family,resource,id))""")
    db.execute("INSERT INTO deleted_resources SELECT family,'entries',id FROM deleted_entries")
    db.execute("DROP TABLE deleted_entries")

    # 旧库中可能已经有仅大小写不同的标识，保留原值及对应记录，仅约束后续写入。
    for table in ("books", "accounts", "entries", "budgets", "movements"):
        db.execute(f"CREATE INDEX {table}_uuid ON {table}(family,id COLLATE NOCASE)")
    db.execute("CREATE INDEX deleted_uuid ON deleted_resources(family,resource,id COLLATE NOCASE)")


def upgrade_sync(db):
    # 每个家庭仅保留最近一次变更。独立随机版本避免恢复备份后复用旧分支的版本号。
    for column in ("workspace_version", "workspace_base", "changed_resource", "changed_id"):
        db.execute(f"ALTER TABLE families ADD COLUMN {column} TEXT")
    for row in db.execute("SELECT selector FROM families").fetchall():
        db.execute("UPDATE families SET workspace_version=? WHERE selector=?", (str(uuid4()), row[0]))

    # 反向扫描使日期和隐含 rowid 同向倒序，调账与关联检查按家庭、账户或账本定位。
    for table, index in (("entries", "by_date"), ("movements", "movements_by_date")):
        db.execute(f"DROP INDEX IF EXISTS {index}")
        db.execute(f"CREATE INDEX {index} ON {table}(family,date)")
        db.execute(f"CREATE INDEX {table}_account ON {table}(family,accountId)")
    db.execute("CREATE INDEX movements_target ON movements(family,toAccountId)")
    db.execute("CREATE INDEX entries_book ON entries(family,bookId)")
