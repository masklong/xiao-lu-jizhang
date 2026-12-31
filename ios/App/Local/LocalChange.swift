import Foundation
import GRDB

// 只在同一个写事务内使用。版本已与磁盘核对，关联规则查看本次提交前的不可变快照。
struct LocalChange {
    let db: Database
    let workspace: LedgerWorkspace
    let checkpoint: (LocalCheckpoint) throws -> Void

    func apply(_ operation: LedgerOperation) throws -> Bool {
        switch operation {
        case .read: return false
        case let .resource(value, deleting):
            switch value {
            case let book as LedgerBook: return try write(book, deleting: deleting)
            case let account as LedgerAccount: return try write(account, deleting: deleting)
            case let entry as Entry: return try write(entry, deleting: deleting)
            case let movement as LedgerMovement: return try write(movement, deleting: deleting)
            case let budget as LedgerBudget: return try write(budget, deleting: deleting)
            default: throw LocalIssue("不支持此类记录。")
            }
        case let .catalog(scope, previous, path, artwork):
            try catalog(scope: scope, previous: previous, path: path, artwork: artwork)
        case let .allocate(book, period, changes):
            try allocate(book: book, period: period, changes: changes)
        case let .copy(id, book, source, period, amounts):
            try copy(id: id, book: book, source: source, period: period, amounts: amounts)
        case let .todo(command, revision):
            try todo(command, revision: revision)
        }
        return true
    }

    func unused(_ table: String, id: String) throws {
        guard UUID(uuidString: id) != nil,
              try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM retired WHERE resource=? AND id=?)",
                                 arguments: [table, id]) == false else { throw LocalIssue.conflict }
    }

    func remove(_ table: String, id: String) throws {
        // 表名只来自已分派的五类资源或待办计划。
        try db.execute(sql: "DELETE FROM \(table) WHERE id=?", arguments: [id])
        guard db.changesCount == 1 else { throw LocalIssue.conflict }
        try RetiredResource(resource: table, id: id).insert(db)
    }

    @discardableResult
    func write<T: WorkspaceResource>(_ input: T, deleting: Bool = false) throws -> Bool {
        let current = workspace[keyPath: T.collection].first { $0.id == input.id }
        if input.revision == 0, !deleting {
            try unused(T.path, id: input.id)
            if let current {
                var expected = input.snapshotValue
                expected.revision = current.revision
                guard current.snapshotValue == expected else { throw LocalIssue.conflict }
                return false
            }
        } else if current?.revision != input.revision || input.revision == Int.max {
            throw LocalIssue.conflict
        }
        if deleting {
            if (current as? LedgerBook)?.primary == true { throw LocalIssue("主账本不能删除。") }
            try remove(T.path, id: input.id)
            return true
        }
        var value = input
        value.revision += 1
        switch value {
        case let book as LedgerBook:
            guard book.primary == ((current as? LedgerBook)?.primary ?? false), !book.primary || !book.archived
            else { throw LocalIssue("主账本不能归档或更换。") }
            try book.save(db)
        case let account as LedgerAccount:
            if let old = current as? LedgerAccount, account.opening != old.opening || account.kind != old.kind {
                throw LocalIssue("账户类型和期初余额不能修改，请使用调账。")
            }
            try account.save(db)
        case let entry as Entry:
            try save(entry, previous: current as? Entry)
        case let movement as LedgerMovement:
            guard current == nil else { throw LocalIssue("请先撤销原变动。") }
            try insert(movement)
        case let budget as LedgerBudget:
            if (current as? LedgerBudget)?.bookId != budget.bookId { try activeBook(budget.bookId) }
            guard budget.category.isEmpty || workspace.choices("expense").contains(budget.category) else {
                throw LocalIssue("请选择已有支出分类。")
            }
            try budget.save(db)
        default: throw LocalIssue("不支持此类记录。")
        }
        return true
    }

    func activeBook(_ id: String) throws {
        guard workspace.books.contains(where: { $0.id == id && !$0.archived }) else {
            throw LocalIssue("账本已归档或删除，请重新选择。")
        }
    }

    private func activeAccount(_ id: String) throws -> LedgerAccount {
        guard let account = workspace.accounts.first(where: { $0.id == id && !$0.archived }) else {
            throw LocalIssue("账户已归档或删除，请重新选择。")
        }
        return account
    }

    private func save(_ item: Entry, previous: Entry?) throws {
        guard item.validFields, let book = item.bookId else { throw LocalIssue("请检查流水金额、分类和账本。") }
        if previous?.bookId != book { try activeBook(book) }
        if let id = item.accountId, previous?.accountId != id { _ = try activeAccount(id) }
        let choices = Set(workspace.choices(item.kind))
        for part in item.parts {
            let retained = previous?.kind == item.kind && previous?.parts.contains { $0.category == part.category } == true
            guard choices.contains(part.category),
                  retained || !item.expense || workspace.children(of: part.category).isEmpty
            else { throw LocalIssue("请重新选择分类，有二级分类时需选择二级。") }
        }
        try LocalRecords.save(item, in: db)
    }

    private func insert(_ movement: LedgerMovement) throws {
        let source = try activeAccount(movement.accountId)
        var target = source
        if let destination = movement.toAccountId { target = try activeAccount(destination) }
        if let expected = movement.expectedBalance {
            let current = AssetBalance.total(for: target, entries: workspace.entries, movements: workspace.movements)
            guard current == Decimal(expected) else { throw LocalIssue("账户余额已经变化，请重新核对。") }
        } else if movement.kind == "adjustment" {
            throw LocalIssue("请先核对调账前的余额。")
        }
        try LocalRecords.insert(movement, in: db)
        try checkpoint(.movement)
    }
}
