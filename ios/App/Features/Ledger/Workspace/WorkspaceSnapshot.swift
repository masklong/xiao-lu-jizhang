import Foundation

// 版本只随已校验的家庭数据存在。切换会话或替换快照时，所有派生结果一起失效。
@MainActor
final class WorkspaceSnapshot {
    nonisolated let value: LedgerWorkspace
    nonisolated let version: UUID?

    lazy var entriesByID = Dictionary(uniqueKeysWithValues: value.entries.map { ($0.id, $0) })
    lazy var entriesByBook = Dictionary(grouping: value.entries, by: \.bookId)
    lazy var budgetsByBook = Dictionary(grouping: value.budgets, by: \.bookId)
    lazy var assets = AssetSummary(accounts: value.accounts, entries: value.entries, movements: value.movements)
    private var month: (book: String, summary: LedgerSummary)?
    private var activity: (accountID: String, history: [AssetActivity])?

    // 仅缓存最近查看的账户。切换隐私或弹出确认框时复用，快照变化后重新计算。
    func accountHistory(for account: LedgerAccount) -> [AssetActivity] {
        if let activity, activity.accountID == account.id { return activity.history }
        let history = AssetActivity.history(for: account, entries: value.entries, movements: value.movements,
                                            books: value.books, accounts: value.accounts)
        activity = (account.id, history)
        return history
    }

    func summary(for book: String, month date: Date) -> LedgerSummary {
        if let month, month.book == book, month.summary.monthKey == LedgerDate.monthKey(date) { return month.summary }
        let summary = LedgerSummary(entries: entriesByBook[book] ?? [], month: date)
        month = (book, summary)
        return summary
    }

    nonisolated init(_ value: LedgerWorkspace, version: UUID? = nil) throws {
        try value.validate()
        self.value = value
        self.version = version
    }

    private nonisolated init(merged: LedgerWorkspace, version: UUID) {
        value = merged
        self.version = version
    }

    // 旧服务返回五个完整集合，不携带版本。增量只能接在请求使用的快照上。
    @concurrent static func decode(_ data: Data, previous: WorkspaceSnapshot?) async throws -> WorkspaceSnapshot {
        guard let update = try? JSONDecoder().decode(WorkspaceUpdate.self, from: data) else {
            throw Failure.invalidResponse
        }
        guard let base = update.base else {
            guard let books = update.books, let accounts = update.accounts, let entries = update.entries,
                  let budgets = update.budgets, let movements = update.movements,
                  update.id == nil, update.after == nil else { throw Failure.invalidResponse }
            let full = LedgerWorkspace(books: books, accounts: accounts, entries: entries,
                                       budgets: budgets, movements: movements, todos: update.todos, catalog: update.catalog, catalogIcons: update.catalogIcons)
            return try WorkspaceSnapshot(full, version: update.version)
        }
        guard update.todos == nil, update.catalog == nil, update.catalogIcons == nil, let previous, previous.version == base, let version = update.version else {
            throw Failure.invalidResponse
        }
        let changes = [update.books != nil, update.accounts != nil, update.entries != nil,
                       update.budgets != nil, update.movements != nil].filter { $0 }.count
        if base == version {
            guard changes == 0, update.id == nil, update.after == nil else { throw Failure.invalidResponse }
            return previous
        }
        guard changes == 1 else { throw Failure.invalidResponse }
        let old = previous.value
        let single = update.entries != nil || update.movements != nil
        guard single || (update.id == nil && update.after == nil) else { throw Failure.invalidResponse }

        // 仅核验新数据。父记录被替换时还需检查历史流水、预算与转账是否仍有关联。
        let check = LedgerWorkspace(books: update.books ?? old.books, accounts: update.accounts ?? old.accounts,
                                    entries: update.entries ?? [], budgets: update.budgets ?? [],
                                    movements: update.movements ?? [], catalog: old.catalog, catalogIcons: old.catalogIcons)
        try check.validate()
        let next = LedgerWorkspace(books: check.books, accounts: check.accounts,
                                   entries: try update.merge(update.entries, into: old.entries),
                                   budgets: update.budgets ?? old.budgets,
                                   movements: try update.merge(update.movements, into: old.movements), todos: old.todos, catalog: old.catalog, catalogIcons: old.catalogIcons)
        if update.books != nil || update.accounts != nil { try next.validateReferences() }
        return WorkspaceSnapshot(merged: next, version: version)
    }
}

private struct WorkspaceUpdate: Decodable {
    let base, version: UUID?
    let id, after: String?
    let books: [LedgerBook]?
    let accounts: [LedgerAccount]?
    let entries: [Entry]?
    let budgets: [LedgerBudget]?
    let movements: [LedgerMovement]?
    let todos: TodoCollection?
    let catalog: [CatalogItem]?
    let catalogIcons: [String: [String: CatalogArtwork]]?

    // 编辑日期时仍按原创建顺序排列。相邻行只允许来自同一自然日。
    func merge<T: DatedResource>(_ changes: [T]?, into rows: [T]) throws -> [T] {
        guard let changes else { return rows }
        guard let id, changes.count <= 1 else { throw Failure.invalidResponse }
        var result = rows
        let index = rows.firstIndex { $0.id == id }
        guard let item = changes.first else {
            guard let index, after == nil else { throw Failure.invalidResponse }
            result.remove(at: index)
            return result
        }
        let day = item.date
        guard item.id == id else { throw Failure.invalidResponse }
        if let index {
            guard item.revision - 1 == rows[index].revision else { throw Failure.invalidResponse }
            if rows[index].date == day {
                let preceding = index > 0 && rows[index - 1].date == day
                guard after == (preceding ? rows[index - 1].id : nil) else { throw Failure.invalidResponse }
                result[index] = item
                return result
            }
            result.remove(at: index)
        } else if item.revision != 1 || after != nil {
            throw Failure.invalidResponse
        }
        if let after {
            guard let i = result.firstIndex(where: { $0.id == after }), result[i].date == day else {
                throw Failure.invalidResponse
            }
            result.insert(item, at: i + 1)
        } else {
            let i = result.firstIndex { $0.date <= day } ?? result.endIndex
            result.insert(item, at: i)
        }
        return result
    }
}
