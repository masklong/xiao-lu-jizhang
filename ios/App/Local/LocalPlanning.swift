import Foundation
import GRDB

extension LocalChange {
    // 图标允许独立替换；自定义名称有子项或历史引用时禁止改名和删除。
    func catalog(scope: String, previous: String, path: String, artwork: CatalogArtwork?) throws {
        let choices = workspace.choices(scope)
        let old = CatalogItem(scope: scope, path: previous)
        let item = CatalogItem(scope: scope, path: path)
        var items = Set(workspace.catalog ?? [])
        guard !choices.isEmpty, !previous.isEmpty || !path.isEmpty,
              previous.isEmpty || choices.contains(previous) else { throw LocalIssue.conflict }
        if !previous.isEmpty {
            if previous != path {
                let used: Bool
                switch scope {
                case "account":
                    used = workspace.accounts.contains { $0.kind == "custom:" + previous }
                default:
                    let expense = scope == "expense"
                    used = workspace.entries.contains { entry in
                        entry.kind == scope && entry.parts.contains { $0.category == previous }
                    } || (expense && (!workspace.children(of: previous).isEmpty ||
                                      workspace.budgets.contains { $0.category == previous } ||
                                      workspace.todos?.plans.contains { $0.spec.expense?.category == previous } == true))
                }
                guard items.remove(old) != nil, !used else { throw LocalIssue("内置或已使用的项目只能更换图标。") }
                try old.delete(db)
            }
            try db.execute(sql: "DELETE FROM icons WHERE scope=? AND path=?", arguments: [scope, previous])
        }
        if !path.isEmpty, previous != path {
            guard !choices.contains(path), item.valid(in: items) else { throw LocalIssue("名称重复或分类层级有误。") }
            try item.insert(db)
        }
        if !path.isEmpty, let artwork {
            try db.execute(sql: "INSERT INTO icons VALUES(?,?,?)", arguments: [scope, path, artwork.raw])
        }
    }

    // 分配的各项先在事务内按原修订写入，再以和页面相同的父子分类规则校验整体额度。
    func allocate(book: String, period: String, changes: [EntrySplit]) throws {
        try activeBook(book)
        let limits = BudgetLimits(workspace.budgets, bookID: book, period: period)
        guard let total = limits.total, !changes.isEmpty,
              Set(changes.map(\.category)).count == changes.count else { throw LocalIssue.conflict }
        var amounts = limits.amounts
        amounts[""] = nil
        for change in changes {
            guard !change.category.isEmpty, (0...Entry.maxAmount).contains(change.amount) else {
                throw LocalIssue("请核对分类和限额。")
            }
            var row = limits.categories.first { $0.category == change.category }
                ?? LedgerBudget(bookId: book, period: period, category: change.category, amount: change.amount)
            row.amount = change.amount
            try write(row, deleting: change.amount == 0)
            amounts[change.category] = change.amount == 0 ? nil : change.amount
        }
        let distribution = BudgetDistribution(amounts)
        guard distribution.assigned <= Decimal(total.amount), distribution.childBalances.values.allSatisfy({ $0 >= 0 })
        else { throw LocalIssue("分类分配不能超过上级限额。") }
    }

    func copy(id: String, book: String, source: String, period: String, amounts: [String: Int]) throws {
        try activeBook(book)
        try unused("copies", id: id)
        let annual = period.count == 4
        let first = period + (annual ? "-01-01" : "-01")
        guard let date = LedgerDate.date(first),
              let current = ReportPeriod(annual ? .year : .month, containing: date),
              let previous = current.shifted(-1), ReportPeriod(current.unit, containing: previous)?.key == source,
              !amounts.isEmpty, BudgetLimits(workspace.budgets, bookID: book, period: source).amounts == amounts,
              BudgetLimits(workspace.budgets, bookID: book, period: period).isEmpty else { throw LocalIssue.conflict }
        for (category, amount) in amounts {
            try write(LedgerBudget(bookId: book, period: period, category: category, amount: amount))
        }
        try RetiredResource(resource: "copies", id: id).insert(db)
    }
}
