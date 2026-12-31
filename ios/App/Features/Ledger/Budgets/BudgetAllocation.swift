import SwiftUI

// 从打开时的预算生成差量。删除必须显式传零，未出现的分类不变。
struct BudgetAllocation: Identifiable {
    let total: LedgerBudget
    let categories: [LedgerBudget]
    let choices: [String]
    var id: String { total.id }

    var original: [EntrySplit] {
        categories.map { EntrySplit(category: $0.category, amount: $0.amount) }
    }

    func changes(to parts: [EntrySplit]) -> [EntrySplit] {
        let before = Dictionary(uniqueKeysWithValues: categories.map { ($0.category, $0.amount) })
        let selected = Set(parts.map(\.category))
        let removed = categories.filter { !selected.contains($0.category) }
        return parts.filter { before[$0.category] != $0.amount }
            + removed.map { EntrySplit(category: $0.category, amount: 0) }
    }

    func current(in rows: [LedgerBudget]) -> Bool {
        let limits = BudgetLimits(rows, bookID: total.bookId, period: total.period)
        return total == limits.total && Set(categories) == Set(limits.categories)
    }
}

extension Store {
    private struct AllocationRequest: Encodable {
        let bookId, period: String
        let changes: [EntrySplit]
    }

    func allocate(_ source: BudgetAllocation, parts: [EntrySplit]) async throws {
        let book = source.total.bookId
        let period = source.total.period
        guard snapshot?.version != nil else { throw Failure("请先升级记账服务并刷新预算") }
        guard currentBook?.id == book, source.current(in: budgets) else {
            throw Failure("本期预算已变化，请返回预算页重新分配")
        }
        let changes = source.changes(to: parts)
        guard !changes.isEmpty else { return }
        let request = AllocationRequest(bookId: book, period: period, changes: changes)
        let body = try JSONEncoder().encode(request)
        guard body.count <= 16 * 1024 else { throw Failure("本次修改的分类过多，请分批保存") }
        let expected = Dictionary(uniqueKeysWithValues: parts.map { ($0.category, $0.amount) })
        func matches(_ rows: [LedgerBudget]) -> Bool {
            let result = BudgetLimits(rows, bookID: book, period: period)
            return result.total == source.total && result.amounts.filter { !$0.key.isEmpty } == expected
        }

        let owner = session
        do {
            try await syncWorkspace("workspace/budgets/allocate", "POST", body) { next in
                guard matches(next.budgets) else { throw Failure.invalidResponse }
            }
        } catch let failure as Failure where owner == session {
            if failure.status == 404 { throw Failure("请升级记账服务后再分配预算") }
            guard failure.uncertainWrite || failure.status == 409 else { throw failure }
            // 回执丢失只读回核对。并发拒绝不能误报成本次成功。
            try await syncWorkspace()
            if failure.uncertainWrite, matches(budgets) { return }
            if !source.current(in: budgets) { throw Failure("家人已修改预算，请返回查看最新限额") }
            throw failure
        }
    }
}

// 圆的面积表示剩余额度，耗尽和超出时保留警示环。
struct BudgetReserve: View {
    let usage: BudgetUsage

    var body: some View {
        let remaining = 1 - min(1, NSDecimalNumber(decimal: usage.ratio).doubleValue)
        ZStack {
            Circle().stroke(usage.tone.opacity(0.3), lineWidth: 2)
            Circle().fill(usage.tone.gradient)
                .scaleEffect(sqrt(max(0, remaining)))
            if remaining == 0 {
                Image(systemName: "exclamationmark").font(.headline.bold()).foregroundStyle(usage.tone)
            }
        }
        .frame(width: 48, height: 48)
        .ledgerMotion(.liquid, value: usage.ratio)
        .accessibilityHidden(true)
    }
}

extension BudgetUsage {
    var tone: Color {
        if ratio >= 1 { return LedgerStyle.coral }
        if ratio >= 0.8 { return LedgerStyle.tangerine }
        return LedgerStyle.mint
    }
}
