import Foundation
import GRDB

// 手机库无账号、成员或授权表。行号只用于保留原创建顺序，稳定标识使用 UUID。
enum LocalSchema {
    static let version = 2

    static func migrate(_ db: Database, creating: UUID?, checkpoint: (LocalCheckpoint) throws -> Void) throws {
        guard let current = try Int.fetchOne(db, sql: "PRAGMA user_version"), current <= version else {
            throw LocalIssue("本机数据来自较新版本，请升级小鹿记账后重试。")
        }
        guard current >= 0 else { throw LocalIssue.damaged }
        if current == 0 {
            guard let creating else { throw LocalIssue.damaged }
            try db.execute(sql: """
                CREATE TABLE metadata(singleton INTEGER PRIMARY KEY CHECK(singleton=1), space TEXT NOT NULL, version TEXT NOT NULL);
                CREATE TABLE books(
                    id TEXT PRIMARY KEY NOT NULL, name TEXT UNIQUE NOT NULL, icon TEXT NOT NULL,
                    archived INTEGER NOT NULL CHECK(archived IN (0,1)), "primary" INTEGER NOT NULL CHECK("primary" IN (0,1)), revision INTEGER NOT NULL,
                    CHECK ("primary"=0 OR archived=0));
                CREATE UNIQUE INDEX one_primary ON books("primary") WHERE "primary"=1;
                CREATE TABLE accounts(
                    id TEXT PRIMARY KEY NOT NULL, name TEXT UNIQUE NOT NULL, kind TEXT NOT NULL,
                    opening INTEGER NOT NULL, included INTEGER NOT NULL CHECK(included IN (0,1)), archived INTEGER NOT NULL CHECK(archived IN (0,1)), revision INTEGER NOT NULL);
                CREATE TABLE entries(
                    id TEXT PRIMARY KEY NOT NULL, bookId TEXT NOT NULL REFERENCES books(id),
                    accountId TEXT REFERENCES accounts(id), amount INTEGER NOT NULL CHECK(amount>0),
                    kind TEXT NOT NULL, category TEXT NOT NULL, date TEXT NOT NULL, note TEXT NOT NULL, revision INTEGER NOT NULL);
                CREATE TABLE splits(
                    entryId TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL, category TEXT NOT NULL, amount INTEGER NOT NULL CHECK(amount>0),
                    PRIMARY KEY(entryId,position), UNIQUE(entryId,category));
                CREATE TABLE movements(
                    id TEXT PRIMARY KEY NOT NULL, accountId TEXT NOT NULL REFERENCES accounts(id),
                    toAccountId TEXT REFERENCES accounts(id), kind TEXT NOT NULL, amount INTEGER NOT NULL,
                    date TEXT NOT NULL, note TEXT NOT NULL, revision INTEGER NOT NULL);
                CREATE TABLE budgets(
                    id TEXT PRIMARY KEY NOT NULL, bookId TEXT NOT NULL REFERENCES books(id),
                    period TEXT NOT NULL, category TEXT NOT NULL, amount INTEGER NOT NULL CHECK(amount>0),
                    revision INTEGER NOT NULL, UNIQUE(bookId,period,category));
                CREATE TABLE catalog(scope TEXT NOT NULL, path TEXT NOT NULL, PRIMARY KEY(scope,path));
                CREATE TABLE icons(scope TEXT NOT NULL, path TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY(scope,path));
                CREATE TABLE plans(
                    id TEXT PRIMARY KEY NOT NULL, revision INTEGER NOT NULL, spec BLOB NOT NULL,
                    state TEXT NOT NULL, cutoff TEXT, gaps BLOB NOT NULL);
                CREATE TABLE results(
                    planId TEXT NOT NULL, due TEXT NOT NULL, title TEXT NOT NULL, action TEXT NOT NULL,
                    finishedAt INTEGER NOT NULL, author TEXT NOT NULL, request TEXT UNIQUE NOT NULL, entryId TEXT,
                    PRIMARY KEY(planId,due));
                CREATE TABLE reopened(
                    planId TEXT NOT NULL REFERENCES plans(id) ON DELETE CASCADE, due TEXT NOT NULL,
                    request TEXT UNIQUE NOT NULL, entryId TEXT, PRIMARY KEY(planId,due));
                CREATE TABLE retired(resource TEXT NOT NULL, id TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY(resource,id));
                """)
            try db.execute(sql: "INSERT INTO metadata VALUES(1,?,?)",
                           arguments: [creating.uuidString, UUID().uuidString])
        }
        if current < 2 {
            // 旧数据先建立大小写无关的唯一约束。任何冲突均回滚原版本，不重建空库。
            for table in ["entries", "movements", "budgets", "books", "accounts", "plans"] {
                try db.execute(sql: "CREATE UNIQUE INDEX \(table)_uuid ON \(table)(id COLLATE NOCASE)")
            }
            try db.execute(sql: """
                CREATE INDEX entry_account ON entries(accountId);
                CREATE INDEX entry_book ON entries(bookId);
                CREATE INDEX movement_from ON movements(accountId);
                CREATE INDEX movement_to ON movements(toAccountId);
                """)
            try checkpoint(.migration)
            try db.execute(sql: "PRAGMA user_version = \(version)")
        }
    }
}

// GRDB 只对计划内嵌的默认值和暂停区间使用 Codable，引用和金额分别受表约束与快照校验。
extension LedgerBook: FetchableRecord, PersistableRecord {
    static let databaseTableName = "books"
}

extension LedgerAccount: FetchableRecord, PersistableRecord {
    static let databaseTableName = "accounts"
}

extension LedgerBudget: FetchableRecord, PersistableRecord {
    static let databaseTableName = "budgets"
}

extension LedgerMovement: FetchableRecord {}

extension Entry: FetchableRecord {}

extension CatalogItem: FetchableRecord, PersistableRecord {
    static let databaseTableName = "catalog"
}

extension TodoPlan: FetchableRecord, PersistableRecord {
    static let databaseTableName = "plans"
}

extension TodoResult: FetchableRecord, PersistableRecord {
    static let databaseTableName = "results"
}

extension ReopenedTodo: FetchableRecord, PersistableRecord {
    static let databaseTableName = "reopened"
}

struct RetiredResource: Codable, FetchableRecord, PersistableRecord, Equatable {
    static let databaseTableName = "retired"
    let resource, id: String
}
