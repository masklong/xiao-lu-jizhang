"""SQLite 连接、结构检查和版本迁移。新库和升级使用同一条事务路径。"""

import sqlite3
from contextlib import closing
from pathlib import Path
from uuid import uuid4

from . import todos
from .ledger import catalog, schema
from .spaces import access, identity


# 初始结构也用于全新数据库，使首次部署和旧版升级走同一条迁移路径。
BASE_SCHEMA = """
CREATE TABLE IF NOT EXISTS families (
  selector TEXT PRIMARY KEY, salt BLOB NOT NULL, verifier BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS members (
  digest BLOB PRIMARY KEY, family TEXT NOT NULL REFERENCES families(selector),
  name TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS entries (
  family TEXT NOT NULL REFERENCES families(selector), id TEXT NOT NULL,
  amount INTEGER NOT NULL CHECK(amount > 0), kind TEXT NOT NULL,
  category TEXT NOT NULL, date TEXT NOT NULL, note TEXT NOT NULL,
  author TEXT NOT NULL, PRIMARY KEY(family, id)
);
CREATE INDEX IF NOT EXISTS by_date ON entries(family, date);
"""


def connect(path, *, create=False):
    # 运行中卷挂载丢失时不能静默创建空账本。
    uri = Path(path).resolve().as_uri() + ("?mode=rwc" if create else "?mode=rw")
    db = sqlite3.connect(uri, timeout=5, uri=True)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys=ON")
    return db


def check_schema(db):
    db.execute("SELECT id,space,recovery FROM users LIMIT 1")
    db.execute("SELECT id,digest,member,device,created,expires FROM sessions LIMIT 1")
    db.execute("SELECT family,title,avatar,revision,invitation,inviteVersion,recoveryVersion,successor FROM profiles LIMIT 1")
    db.execute("SELECT member,admin,permissions,version FROM grants LIMIT 1")
    db.execute("SELECT family,id,member,source,digest,result FROM copy_receipts LIMIT 1")
    db.execute("SELECT family,entryId,position,category,amount FROM entry_splits LIMIT 1")
    db.execute("SELECT family,id,revision,spec,state,cutoff,gaps FROM todo_plans LIMIT 1")
    db.execute("SELECT family,planId,due,title,action,finishedAt,member,entryId,request FROM todo_results LIMIT 1")
    db.execute("SELECT space,family,member,request FROM family_links LIMIT 1")
    db.execute("SELECT family,scope,path,icon FROM catalog LIMIT 1")
    db.execute("SELECT subject,space,salt,password_hash FROM identities LIMIT 1").fetchone()
    # 用实际查询检查各表与修订字段，避免只靠库文件存在或版本号判断健康。
    db.execute("""SELECT (SELECT bookId FROM entries LIMIT 1),
                         (SELECT isPrimary FROM books LIMIT 1),
                         (SELECT opening FROM accounts LIMIT 1),
                         (SELECT copyId FROM budgets LIMIT 1),
                         (SELECT itemCount FROM budget_copies LIMIT 1),
                         (SELECT accountId FROM movements LIMIT 1),
                         (SELECT recovery_digest FROM families LIMIT 1),
                         (SELECT owner FROM members LIMIT 1),
                         (SELECT id FROM deleted_resources LIMIT 1)""").fetchone()
    db.execute("SELECT workspace_version,workspace_base,changed_resource,changed_id FROM families LIMIT 1").fetchone()


def upgrade_members(db):
    db.execute("ALTER TABLE families ADD COLUMN recovery_digest BLOB")
    db.execute("ALTER TABLE members ADD COLUMN id TEXT")
    db.execute("ALTER TABLE members ADD COLUMN owner INTEGER NOT NULL DEFAULT 0")
    db.execute("CREATE UNIQUE INDEX member_id ON members(id)")
    db.execute("CREATE UNIQUE INDEX family_owner ON members(family) WHERE owner=1")
    db.execute("CREATE INDEX family_members ON members(family, name)")
    db.execute("ALTER TABLE entries ADD COLUMN author_id TEXT")
    db.execute("ALTER TABLE entries ADD COLUMN revision INTEGER NOT NULL DEFAULT 1")
    db.execute("""CREATE TABLE deleted_entries (
        family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
        id TEXT NOT NULL, PRIMARY KEY(family, id))""")

    # 旧版成员只能新增，首个成员即创建者。重名作者无法可靠归属，保留原流水。
    db.execute("UPDATE members SET owner=1 WHERE rowid IN (SELECT min(rowid) FROM members GROUP BY family)")
    for row in db.execute("SELECT rowid FROM members").fetchall():
        db.execute("UPDATE members SET id=? WHERE rowid=?", (str(uuid4()), row["rowid"]))
    # v0 只有作者文字。即使当前只剩一个同名成员，也没有可验证的历史身份依据。
    # 保留 author 和空 author_id。v1 及以后的原有关联由账本迁移原样带入。


def initialize(path, *, create=True):
    with closing(connect(path, create=create)) as db, db:
        # 部署时只升级已有账本，挂载错误或空文件均不得初始化新库。
        if not create and not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='families'").fetchone():
            raise RuntimeError("未找到已有数据库，请核对独立数据盘")
        db.executescript("BEGIN IMMEDIATE;\n" + BASE_SCHEMA)
        version = db.execute("PRAGMA user_version").fetchone()[0]
        if version == 9:
            access.validate(db)
            check_schema(db)
            return
        if version not in (0, 1, 2, 3, 4, 5, 6, 7, 8):
            raise RuntimeError("账本数据版本与当前服务不兼容")
        if version == 0:
            upgrade_members(db)
        if db.execute("PRAGMA foreign_key_check").fetchone():
            raise RuntimeError("旧账本关联异常，请先检查备份")

        if version < 2:
            schema.upgrade(db)
        if version < 3:
            schema.upgrade_sync(db)
        if version < 4:
            identity.upgrade(db)
        if version < 5:
            identity.upgrade_links(db)
            db.execute("""CREATE TABLE catalog (
                family TEXT NOT NULL REFERENCES families(selector) ON DELETE CASCADE,
                scope TEXT NOT NULL, path TEXT NOT NULL, PRIMARY KEY(family,scope,path))""")
        if version < 6:
            catalog.upgrade(db)
        if version < 7:
            todos.upgrade(db)
        # 旧流水保持单行。拆分份额随原流水删除，账户余额始终只读主表。
        db.execute("""CREATE TABLE IF NOT EXISTS entry_splits (
            family TEXT NOT NULL, entryId TEXT NOT NULL, position INTEGER NOT NULL,
            category TEXT NOT NULL, amount INTEGER NOT NULL CHECK(amount > 0),
            PRIMARY KEY(family,entryId,position), UNIQUE(family,entryId,category),
            FOREIGN KEY(family,entryId) REFERENCES entries(family,id) ON DELETE CASCADE)""")
        if db.execute("PRAGMA foreign_key_check").fetchone():
            raise RuntimeError("升级后账本关联异常，请先检查备份")
        access.upgrade(db)
        check_schema(db)
        db.execute("PRAGMA user_version=9")
