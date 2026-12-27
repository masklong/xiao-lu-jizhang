import Foundation

enum AssetKind {
    static func title(_ kind: String) -> String {
        switch kind {
        case "cash": return "现金"
        case "bank": return "储蓄卡"
        case "wallet": return "电子钱包"
        case "investment": return "投资理财"
        case "receivable": return "应收款"
        case "credit": return "信用卡"
        case "loan": return "贷款"
        default: return "其他"
        }
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "cash": return "banknote.fill"
        case "bank": return "building.columns.fill"
        case "wallet": return "wallet.pass.fill"
        case "investment": return "chart.line.uptrend.xyaxis"
        case "receivable": return "person.crop.circle.badge.plus"
        case "credit": return "creditcard.fill"
        case "loan": return "calendar.badge.clock"
        default: return "tray.fill"
        }
    }

    static func isCredit(_ kind: String) -> Bool {
        kind == "credit" || kind == "loan"
    }
}

enum AssetBalance {
    // 记账金额与转账金额一律为正，负号只由收支方向或账户所处的一侧决定。
    static func change(_ entry: Entry) -> Decimal {
        entry.expense ? -Decimal(entry.amount) : Decimal(entry.amount)
    }

    static func changes(_ movement: LedgerMovement) -> [(id: String, amount: Decimal)] {
        let amount = Decimal(movement.amount)
        if let destination = movement.toAccountId {
            return [(movement.accountId, -amount), (destination, amount)]
        }
        return [(movement.accountId, amount)]
    }

    static func total(for account: LedgerAccount, entries: [Entry], movements: [LedgerMovement]) -> Decimal {
        var result = Decimal(account.opening)
        for entry in entries where entry.accountId == account.id {
            result += change(entry)
        }
        for movement in movements {
            for leg in changes(movement) where leg.id == account.id {
                result += leg.amount
            }
        }
        return result
    }

    // 沿用记账金额的精度和上限，期初与目标余额额外允许零。
    static func signed(_ input: String, negative: Bool) -> Int? {
        let text = input.trimmed
        if text.range(of: #"^0{1,10}([.,]0{0,2})?$"#, options: .regularExpression) != nil { return 0 }
        guard let cents = LedgerMoney.cents(text) else { return nil }
        return negative ? -cents : cents
    }

    // 余额调整保存差额；使用打开编辑器时的旧余额做并发校验。
    static func adjustment(from balance: Decimal, to target: Int) -> (before: Int, amount: Int)? {
        let delta = Decimal(target) - balance
        guard delta != 0, abs(delta) <= Decimal(Entry.maxAmount),
              let before = Int(exactly: NSDecimalNumber(decimal: balance)),
              let amount = Int(exactly: NSDecimalNumber(decimal: delta)) else { return nil }
        return (before, amount)
    }
}

struct AssetSlice: Identifiable {
    let id: String
    let amount: Decimal

    static func ranked(_ values: [String: Decimal]) -> [AssetSlice] {
        values.map { AssetSlice(id: $0.key, amount: $0.value) }
            .sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
}

private struct AssetMonth {
    let id: String
    let assets: Decimal
    let debt: Decimal
    var net: Decimal { assets - debt }
}

struct AssetSummary {
    let balances: [String: Decimal]
    let assets: Decimal
    let debt: Decimal
    var net: Decimal { assets - debt }
    let composition: [AssetSlice]
    let debtComposition: [AssetSlice]
    private let months: [AssetMonth]

    var trend: [AssetSlice] { history(\.net) }
    var assetTrend: [AssetSlice] { history(\.assets) }
    var debtTrend: [AssetSlice] { history(\.debt) }

    private func history(_ metric: KeyPath<AssetMonth, Decimal>) -> [AssetSlice] {
        months.map { AssetSlice(id: $0.id, amount: $0[keyPath: metric]) }
    }

    init(accounts: [LedgerAccount], entries: [Entry], movements: [LedgerMovement]) {
        // 账户跨账本共用，归档只影响日常选择。是否参与汇总完全由 included 决定。
        let included = Set(accounts.filter(\.included).map(\.id))
        var values = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, Decimal($0.opening)) })
        var monthly = [String: [String: Decimal]]()

        func apply(_ id: String, _ date: String, _ amount: Decimal) {
            guard values[id] != nil else { return }
            if included.contains(id) {
                monthly[String(date.prefix(7)), default: [:]][id, default: 0] += amount
            } else {
                // 未计入的账户仍需显示实际余额，但不能给家庭趋势添加月份。
                values[id, default: 0] += amount
            }
        }

        for entry in entries {
            if let id = entry.accountId { apply(id, entry.date, AssetBalance.change(entry)) }
        }
        for movement in movements {
            for leg in AssetBalance.changes(movement) {
                apply(leg.id, movement.date, leg.amount)
            }
        }

        var owned = Decimal.zero
        var owing = Decimal.zero
        for account in accounts where account.included {
            owned += max(Decimal(account.opening), 0)
            owing += max(-Decimal(account.opening), 0)
        }

        // 先按月合并各账本对同一账户的影响，再按月末正负余额分类。账户过零时两边都要更新。
        var history = [AssetMonth]()
        for (month, changes) in monthly.sorted(by: { $0.key < $1.key }) {
            for (id, delta) in changes {
                guard let before = values[id] else { continue }
                let after = before + delta
                owned += max(after, 0) - max(before, 0)
                owing += max(-after, 0) - max(-before, 0)
                values[id] = after
            }
            history.append(AssetMonth(id: month, assets: owned, debt: owing))
        }

        var positive = [String: Decimal]()
        var negative = [String: Decimal]()
        for account in accounts where account.included {
            guard let amount = values[account.id] else { continue }
            if amount > 0 { positive[account.kind, default: 0] += amount }
            if amount < 0 { negative[account.kind, default: 0] -= amount }
        }
        balances = values
        assets = owned
        debt = owing
        composition = AssetSlice.ranked(positive)
        debtComposition = AssetSlice.ranked(negative)
        months = history
    }
}

struct AssetActivity: Identifiable {
    let id: String
    let date: String
    let title: String
    let caption: String
    let amount: Decimal
    let movement: LedgerMovement?

    // 账本收支和资产变动共用时间线，但只允许在此撤销转账或调账。
    static func history(for account: LedgerAccount, entries: [Entry], movements: [LedgerMovement],
                        books: [LedgerBook], accounts: [LedgerAccount]) -> [AssetActivity] {
        let names = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let ledgers = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0.name) })
        var result = [AssetActivity]()
        for item in entries where item.accountId == account.id {
            let book = item.bookId.flatMap { ledgers[$0] }
            let caption = [item.date, book, item.author, item.note].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: " · ")
            result.append(AssetActivity(id: "entry." + item.id, date: item.date, title: item.category,
                                        caption: caption, amount: AssetBalance.change(item), movement: nil))
        }
        for item in movements {
            guard let leg = AssetBalance.changes(item).first(where: { $0.id == account.id }) else { continue }
            let title: String
            if let target = item.toAccountId {
                let counterpart = account.id == target ? item.accountId : target
                let direction = account.id == target ? "转入自 " : "转出至 "
                title = direction + (names[counterpart] ?? "其他账户")
            } else {
                title = "余额调整"
            }
            let caption = [item.date, item.note].filter { !$0.isEmpty }.joined(separator: " · ")
            result.append(AssetActivity(id: "movement." + item.id, date: item.date, title: title,
                                        caption: caption, amount: leg.amount, movement: item))
        }
        return result.sorted { $0.date > $1.date }
    }
}
