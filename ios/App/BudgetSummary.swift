import Foundation

struct BudgetUsage: Identifiable {
    let budget: LedgerBudget
    let spent: Decimal
    var id: String { budget.id }
    var limit: Decimal { Decimal(budget.amount) }
    var balance: Decimal { limit - spent }
    var ratio: Decimal { spent / limit }
    var exceeded: Bool { balance < 0 }

    // 可用额度向下取整到分，按天使用不会因为四舍五入超支。
    func dailyAvailable(days: Int) -> Decimal? {
        guard days > 0 else { return nil }
        var value = max(0, balance) / Decimal(days)
        var rounded = Decimal.zero
        NSDecimalRound(&rounded, &value, 0, .down)
        return rounded
    }
}

struct BudgetSummary {
    let period: ReportPeriod
    let bookID: String
    let spent: Decimal
    let total: BudgetUsage?
    let categories: [BudgetUsage]
    let remainingDays: Int
    let previousKey: String?
    let availableCategories: [String]

    var categoryLimits: Decimal { categories.reduce(0) { $0 + $1.limit } }

    init(entries: [Entry], budgets: [LedgerBudget], bookID: String, period: ReportPeriod, today: Date = Date()) {
        self.bookID = bookID
        self.period = period
        remainingDays = period.remainingDays(on: today)

        // 月、年预算彼此独立。总支出包括未设分类预算的消费，不将分类限额叠加到总预算。
        let currentEntries = entries.filter { $0.bookId == bookID && $0.expense }
        let amounts = period.filter(currentEntries, expense: true).reduce(into: [String: Decimal]()) { result, item in
            result[item.category, default: 0] += Decimal(item.amount)
        }
        let sum = amounts.values.reduce(Decimal.zero, +)
        spent = sum
        let bookBudgets = budgets.filter { $0.bookId == bookID }
        let current = bookBudgets.filter { $0.period == period.key }
        total = current.first(where: { $0.category.isEmpty }).map { BudgetUsage(budget: $0, spent: sum) }
        categories = current.filter { !$0.category.isEmpty }
            .map { BudgetUsage(budget: $0, spent: amounts[$0.category] ?? 0) }
            .sorted { $0.ratio == $1.ratio ? $0.budget.category < $1.budget.category : $0.ratio > $1.ratio }

        let used = Set(current.map(\.category))
        let custom = Set(currentEntries.map(\.category)).subtracting(LedgerCategory.expenses)
        availableCategories = (LedgerCategory.expenses + custom.sorted()).filter { !used.contains($0) }

        // 只对整期空白且上期有预算的情形开放复制，服务端再原子校验一次。
        if current.isEmpty, let date = period.shifted(-1), let previous = ReportPeriod(period.unit, containing: date),
           bookBudgets.contains(where: { $0.period == previous.key }) {
            previousKey = previous.key
        } else {
            previousKey = nil
        }
    }
}
