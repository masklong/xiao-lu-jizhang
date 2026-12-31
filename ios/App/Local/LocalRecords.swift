import Foundation
import GRDB

// 按原创建顺序交换，回到快照时再按自然日稳定排序，以便编辑日期后仍能还原同日先后。
struct LocalRecords: Codable, Equatable {
    var workspace: LedgerWorkspace
    var retired: [RetiredResource]

    static func read(_ db: Database) throws -> Self {
        var parts = [String: [EntrySplit]]()
        for row in try Row.fetchAll(db, sql: "SELECT * FROM splits ORDER BY entryId,position") {
            let id: String = try row.decode(forColumn: "entryId")
            guard try row.decode(Int.self, forColumn: "position") == (parts[id]?.count ?? 0) else { throw LocalIssue.damaged }
            parts[id, default: []].append(try EntrySplit(category: row.decode(forColumn: "category"), amount: row.decode(forColumn: "amount")))
        }
        var entries = try Entry.fetchAll(db, sql: "SELECT *, '我' AS author FROM entries ORDER BY rowid DESC")
        for i in entries.indices { entries[i].splits = parts.removeValue(forKey: entries[i].id) }
        guard parts.isEmpty else { throw LocalIssue.damaged }

        var icons = [String: [String: CatalogArtwork]]()
        for row in try Row.fetchAll(db, sql: "SELECT * FROM icons") {
            let scope: String = try row.decode(forColumn: "scope")
            let path: String = try row.decode(forColumn: "path")
            icons[scope, default: [:]][path] = try CatalogArtwork(row.decode(forColumn: "value"))
        }
        let todos = try TodoCollection(
            plans: TodoPlan.fetchAll(db, sql: "SELECT * FROM plans ORDER BY rowid"),
            results: TodoResult.fetchAll(db, sql: "SELECT * FROM results ORDER BY rowid DESC"),
            reopened: ReopenedTodo.fetchAll(db, sql: "SELECT * FROM reopened ORDER BY rowid"))
        let value = try LedgerWorkspace(
            books: LedgerBook.fetchAll(db, sql: "SELECT * FROM books ORDER BY rowid"),
            accounts: LedgerAccount.fetchAll(db, sql: "SELECT * FROM accounts ORDER BY rowid"),
            entries: entries,
            budgets: LedgerBudget.fetchAll(db, sql: "SELECT * FROM budgets ORDER BY period DESC,category"),
            movements: LedgerMovement.fetchAll(db, sql: "SELECT * FROM movements ORDER BY rowid DESC"),
            todos: todos, catalog: CatalogItem.fetchAll(db, sql: "SELECT * FROM catalog ORDER BY rowid"), catalogIcons: icons)
        return try Self(workspace: value, retired: RetiredResource.fetchAll(db, sql: "SELECT * FROM retired ORDER BY rowid"))
    }

    func snapshot(version: UUID) throws -> WorkspaceSnapshot {
        let data = workspace
        let ordered = LedgerWorkspace(books: data.books, accounts: data.accounts,
                                      entries: data.entries.sorted { $0.date > $1.date }, budgets: data.budgets,
                                      movements: data.movements.sorted { $0.date > $1.date },
                                      todos: data.todos, catalog: data.catalog, catalogIcons: data.catalogIcons)
        let snapshot = try WorkspaceSnapshot(ordered, version: version)
        let expense = Set(data.choices("expense"))
        let income = Set(data.choices("income"))
        guard data.books.first?.primary == true,
              data.entries.allSatisfy({ item in
                  item.author == "我" && item.memberId == nil &&
                      item.parts.allSatisfy { (item.expense ? expense : income).contains($0.category) }
              }),
              data.budgets.allSatisfy({ $0.category.isEmpty || expense.contains($0.category) }),
              Set(data.books.map(\.name)).count == data.books.count,
              Set(data.accounts.map(\.name)).count == data.accounts.count else { throw LocalIssue.damaged }
        try validateHistory()
        return snapshot
    }

    // 流水和计划允许单独删除。只有存在删除凭据时，历史办理记录才可以继续指向它们。
    private func validateHistory() throws {
        guard let todos = workspace.todos else { throw LocalIssue.damaged }
        let live = [
            "books": Set(workspace.books.map(\.id)), "accounts": Set(workspace.accounts.map(\.id)),
            "entries": Set(workspace.entries.map(\.id)), "movements": Set(workspace.movements.map(\.id)),
            "budgets": Set(workspace.budgets.map(\.id)), "plans": Set(todos.plans.map(\.id))
        ]
        var deleted = [String: Set<String>]()
        for record in retired {
            guard live[record.resource] != nil || ["copies", "requests"].contains(record.resource),
                  UUID(uuidString: record.id) != nil,
                  deleted[record.resource, default: []].insert(record.id).inserted else { throw LocalIssue.damaged }
        }
        for (name, ids) in live {
            let old = deleted[name] ?? []
            guard Set((Array(ids) + old).map { $0.lowercased() }).count == ids.count + old.count else {
                throw LocalIssue.damaged
            }
        }
        func known(_ table: String, _ id: String) -> Bool {
            live[table]?.contains(id) == true || deleted[table]?.contains(id) == true
        }
        for plan in todos.plans {
            if let expense = plan.spec.expense {
                guard known("books", expense.bookId),
                      expense.accountId.map({ known("accounts", $0) }) != false else { throw LocalIssue.damaged }
            }
        }
        var links = Set<String>()
        func check(_ plan: String, _ request: String, _ entry: String?) throws {
            guard known("plans", plan), known("requests", request) else { throw LocalIssue.damaged }
            if let entry, !known("entries", entry) || !links.insert(entry).inserted { throw LocalIssue.damaged }
        }
        for result in todos.results {
            guard result.author == "我" else { throw LocalIssue.damaged }
            try check(result.planId, result.request, result.entryId)
        }
        for open in todos.reopened ?? [] {
            guard live["plans"]?.contains(open.planId) == true else { throw LocalIssue.damaged }
            try check(open.planId, open.request, open.entryId)
        }
    }

    // 仅在新库中调用，绝不执行外部备份内的 SQL 或加载未知的数据库文件。
    func insert(into db: Database) throws {
        let value = workspace
        for book in value.books { try book.insert(db) }
        for account in value.accounts { try account.insert(db) }
        for entry in value.entries.reversed() { try Self.save(entry, in: db) }
        for movement in value.movements.reversed() { try Self.insert(movement, in: db) }
        for budget in value.budgets { try budget.insert(db) }
        for item in value.catalog ?? [] { try item.insert(db) }
        for (scope, icons) in value.catalogIcons ?? [:] {
            for (path, artwork) in icons {
                try db.execute(sql: "INSERT INTO icons VALUES(?,?,?)", arguments: [scope, path, artwork.raw])
            }
        }
        for plan in value.todos?.plans ?? [] { try plan.insert(db) }
        for result in (value.todos?.results ?? []).reversed() { try result.insert(db) }
        for open in value.todos?.reopened ?? [] { try open.insert(db) }
        for record in retired { try record.insert(db) }
    }

    static func save(_ entry: Entry, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO entries(id,bookId,accountId,amount,kind,category,date,note,revision)
            VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
            bookId=excluded.bookId,accountId=excluded.accountId,amount=excluded.amount,kind=excluded.kind,
            category=excluded.category,date=excluded.date,note=excluded.note,revision=excluded.revision
            """, arguments: [entry.id, entry.bookId, entry.accountId, entry.amount, entry.kind,
                             entry.category, entry.date, entry.note, entry.revision])
        try db.execute(sql: "DELETE FROM splits WHERE entryId=?", arguments: [entry.id])
        for (index, split) in (entry.splits ?? []).enumerated() {
            try db.execute(sql: "INSERT INTO splits VALUES(?,?,?,?)",
                           arguments: [entry.id, index, split.category, split.amount])
        }
    }

    static func insert(_ movement: LedgerMovement, in db: Database) throws {
        try db.execute(sql: "INSERT INTO movements VALUES(?,?,?,?,?,?,?,?)",
                       arguments: [movement.id, movement.accountId, movement.toAccountId, movement.kind,
                                   movement.amount, movement.date, movement.note, movement.revision])
    }
}
