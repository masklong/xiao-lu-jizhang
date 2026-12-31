import Foundation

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
        guard let cents = LedgerMoney.cents(input, allowZero: true) else { return nil }
        return negative ? -cents : cents
    }

    // 余额调整保存差额，始终使用用户最后核对的余额做并发校验。
    static func adjustment(from balance: Decimal, to target: Int) -> (before: Int, amount: Int)? {
        let delta = Decimal(target) - balance
        guard delta != 0, abs(delta) <= Decimal(Entry.maxAmount),
              let before = Int(exactly: NSDecimalNumber(decimal: balance)),
              let amount = Int(exactly: NSDecimalNumber(decimal: delta)) else { return nil }
        return (before, amount)
    }

    // 只有可用的信用卡或贷款才能一键填入欠款。隐藏金额时不向表单或读屏暴露余额。
    static func repaymentAmount(for account: LedgerAccount?, balances: [String: Decimal], hidden: Bool) -> Int? {
        guard !hidden, let account, !account.archived, AssetKind.isCredit(account.kind),
              let balance = balances[account.id], balance < 0, -balance <= Decimal(Entry.maxAmount) else { return nil }
        return Int(exactly: NSDecimalNumber(decimal: -balance))
    }

    // 全额填入只对当时的转入账户及欠款有效。更换账户或余额变化后必须重新填入或手动输入。
    struct DebtFill: Equatable {
        let accountID: String
        let amount: Int

        func matches(destination: String, balances: [String: Decimal]) -> Bool {
            accountID == destination && balances[destination] == -Decimal(amount)
        }
    }

    // 转入信用卡或贷款时，连同本次看到的余额一起提交，由服务器在写入事务内复核。
    static func transfer(id: String, source: String, destination: String, amount: Int, date: String, note: String,
                         fill: DebtFill?, accounts: [LedgerAccount], balances: [String: Decimal]) -> LedgerMovement? {
        guard source != destination, accounts.contains(where: { $0.id == source && !$0.archived }),
              let target = accounts.first(where: { $0.id == destination && !$0.archived }) else { return nil }
        if let fill {
            guard fill.amount == amount, fill.matches(destination: destination, balances: balances) else { return nil }
        }
        var expectedBalance: Int?
        if AssetKind.isCredit(target.kind) {
            guard let balance = balances[destination],
                  let cents = Int(exactly: NSDecimalNumber(decimal: balance)) else { return nil }
            expectedBalance = cents
        }
        return LedgerMovement(id: id, kind: "transfer", accountId: source, toAccountId: destination,
                              amount: amount, date: date, note: note, expectedBalance: expectedBalance)
    }

    // 隐藏金额时提示不含数字，但余额变化仍会使上次确认失效。
    struct RepaymentReview: Equatable {
        let movement: LedgerMovement
        let balance: Decimal
        let message: String
    }

    static func repaymentReview(for movement: LedgerMovement, accounts: [LedgerAccount],
                                balances: [String: Decimal], hidden: Bool) -> RepaymentReview? {
        guard movement.kind == "transfer", let id = movement.toAccountId,
              let card = accounts.first(where: { $0.id == id && AssetKind.isCredit($0.kind) }),
              let balance = balances[id] else { return nil }
        let after = balance + Decimal(movement.amount)
        guard after > 0 else { return nil }
        let result = hidden ? "将有正余额" : "将有 \(LedgerMoney.display(after)) 正余额"
        return RepaymentReview(movement: movement, balance: balance,
                               message: "转入后，「\(card.name)」\(result)。这笔转账不会计入支出。")
    }

    static func exclusionImpact(balance: Decimal, hidden: Bool, scope: String = "家庭") -> String {
        if hidden { return "\(scope)净资产将按此账户的余额重新计算。账户余额和历史记录不变。" }
        guard balance != 0 else { return "账户余额为零，\(scope)净资产不变。" }
        let direction = balance > 0 ? "减少" : "增加"
        return "与计入时相比，\(scope)净资产将\(direction) \(LedgerMoney.display(abs(balance)))。账户余额和历史记录不变。"
    }

    // 按每一端原始变动的反方向说明影响，隐藏时也不生成金额的朗读文本。
    static func undoMessage(for movement: LedgerMovement, accounts: [LedgerAccount], hidden: Bool) -> String {
        let lines = changes(movement).map { leg in
            let name = accounts.first { $0.id == leg.id }?.name ?? "原账户"
            let amount = hidden ? "" : " " + LedgerMoney.display(abs(leg.amount))
            return "「\(name)」余额" + (leg.amount < 0 ? "增加" : "减少") + amount
        }
        return "撤销后，" + lines.joined(separator: "，") + "。收支不变。"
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
        // 所有月份都参与余额回算，趋势图只缓存最近六个有记录月份。
        months = Array(history.suffix(6))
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
            result.append(AssetActivity(id: "entry." + item.id, date: item.date, title: item.categoryTitle,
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
