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

// 分配草稿和已保存的限额共用同一层级规则。未设一级限额时，子项直接占用总额。
struct BudgetDistribution {
    private(set) var assigned: Decimal = 0
    private(set) var childBalances: [String: Decimal] = [:]
    private var parents: [String: String] = [:]

    init(_ limits: [String: Int], nested: Bool = true) {
        for (name, amount) in limits {
            let path = ExpensePath(name)
            if nested, path.child != nil, let limit = limits[path.root] {
                parents[name] = path.root
                childBalances[path.root, default: Decimal(limit)] -= Decimal(amount)
            } else {
                assigned += Decimal(amount)
            }
        }
    }

    func available(_ path: String, total: Int) -> Decimal {
        if let parent = parents[path], let balance = childBalances[parent] { return balance }
        return Decimal(total) - assigned
    }
}

// 预览、限额核对和复制回执使用同一份分组，总预算始终独立于分类。
struct BudgetLimits {
    let period: String
    let total: LedgerBudget?
    let categories: [LedgerBudget]
    private let distribution: BudgetDistribution

    init(_ budgets: [LedgerBudget], bookID: String, period: String) {
        let rows = budgets.filter { $0.bookId == bookID && $0.period == period }
        self.period = period
        total = rows.first { $0.category.isEmpty }
        categories = rows.filter { !$0.category.isEmpty }
        distribution = BudgetDistribution(Dictionary(uniqueKeysWithValues: categories.map { ($0.category, $0.amount) }))
    }

    var isEmpty: Bool { total == nil && categories.isEmpty }
    var amounts: [String: Int] {
        var result = Dictionary(uniqueKeysWithValues: categories.map { ($0.category, $0.amount) })
        result[""] = total?.amount
        return result
    }

    var categorySum: Decimal { distribution.assigned }

    var childExcess: [String: Decimal] {
        distribution.childBalances.compactMapValues { $0 < 0 ? -$0 : nil }
    }

    var excess: Decimal? {
        guard let total else { return nil }
        let difference = categorySum - Decimal(total.amount)
        return difference > 0 ? difference : nil
    }

    var copyMessage: String? {
        guard !isEmpty else { return nil }
        if categories.isEmpty { return "已复制总预算" }
        let count = "\(categories.count) 个分类"
        return total == nil ? "已复制 \(count)" : "已复制总预算和 \(count)"
    }
}

struct BudgetSummary {
    let period: ReportPeriod
    let bookID: String
    let spent: Decimal
    let total: BudgetUsage?
    let categories: [BudgetUsage]
    let remainingDays: Int
    let limits: BudgetLimits
    let previous: BudgetLimits?
    let availableCategories: [String]

    var previousKey: String? { previous?.period }
    var categoryLimits: Decimal { limits.categorySum }

    init(entries: [Entry], budgets: [LedgerBudget], bookID: String, period: ReportPeriod, today: Date = Date(),
         choices: [String] = LedgerCategory.expenses) {
        self.bookID = bookID
        self.period = period
        remainingDays = period.remainingDays(on: today)

        // 可选分类保留本账本历史支出分类，金额只统计本期，包括未设分类预算的消费。
        var names = Set<String>()
        var amounts = [String: Decimal]()
        var sum = Decimal.zero
        for item in entries where item.bookId == bookID && item.expense {
            let included = period.contains(item.date)
            if included { sum += Decimal(item.amount) }
            for part in item.parts {
                let path = ExpensePath(part.category)
                names.insert(part.category)
                names.insert(path.root)
                guard included else { continue }
                amounts[path.root, default: 0] += Decimal(part.amount)
                if path.child != nil { amounts[part.category, default: 0] += Decimal(part.amount) }
            }
        }
        spent = sum
        limits = BudgetLimits(budgets, bookID: bookID, period: period.key)
        total = limits.total.map { BudgetUsage(budget: $0, spent: sum) }
        categories = limits.categories
            .map { BudgetUsage(budget: $0, spent: amounts[$0.category] ?? 0) }
            .sorted { $0.ratio == $1.ratio ? $0.budget.category < $1.budget.category : $0.ratio > $1.ratio }

        let used = Set(limits.categories.map(\.category))
        let custom = names.subtracting(choices)
        availableCategories = (choices + custom.sorted()).filter { !used.contains($0) }

        // 只对整期空白且上期有预算的情形开放复制，服务端再原子校验一次。
        if limits.isEmpty, let date = period.shifted(-1), let prior = ReportPeriod(period.unit, containing: date) {
            let source = BudgetLimits(budgets, bookID: bookID, period: prior.key)
            previous = source.isEmpty ? nil : source
        } else {
            previous = nil
        }
    }
}
