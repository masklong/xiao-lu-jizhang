import Foundation

extension LedgerBudget {
    // 已有预算只按原标识查找。新建时额外识别家人抢先设置的同一分类，禁止直接覆盖。
    func current(in budgets: [LedgerBudget]) -> LedgerBudget? {
        if let exact = budgets.first(where: { $0.id == id }) { return exact }
        guard revision == 0 else { return nil }
        return budgets.first { $0.bookId == bookId && $0.period == period && $0.category == category }
    }
}

enum BudgetSaveResult {
    case saved
    case review
}

enum BudgetCopyResult: Equatable {
    case copied(String)
    case refreshed
}

extension Store {
    // 冲突和丢响应都只回读一次。预算仍保留原标识和修订号，复核前不重放写入。
    private func refreshBudgets(after failure: Failure, in bookID: String, session expected: Session?) async throws {
        guard expected != nil, session == expected,
              failure.uncertainWrite || failure.status == 404 || failure.status == 409 || failure.status == 422
        else { throw failure }
        do {
            try await syncWorkspace()
        } catch let check as Failure {
            guard session == expected else { throw check }
            throw Failure("暂时无法核对预算，网络恢复后请下拉刷新。")
        }
        guard currentBook?.id == bookID else { throw Failure("原账本已不可用，请返回查看其他账本。") }
    }

    func saveBudget(_ budget: LedgerBudget, deleting: Bool) async throws -> BudgetSaveResult {
        guard currentBook?.id == budget.bookId else { throw Failure("账本已切换，请重新选择预算。") }
        let expected = session
        do {
            try await write(budget, deleting: deleting)
            return .saved
        } catch let failure as Failure {
            try await refreshBudgets(after: failure, in: budget.bookId, session: expected)
            guard let current = budget.current(in: budgets) else {
                if deleting { return .saved }
                if budget.revision > 0 { return .review }
                throw Failure("还没查到这项预算，草稿已保留。请核对后再保存。")
            }
            // 只将原标识、修订号和内容都吻合的丢响应认定为本次保存成功。
            if failure.uncertainWrite, !deleting, current.revision > budget.revision {
                var target = budget
                target.revision = current.revision
                if target == current { return .saved }
            }
            if current.id != budget.id || current.revision != budget.revision { return .review }
            throw Failure("预算尚未更新，请核对后再试。")
        }
    }

    func copyAndCheckBudgets(bookID: String, from source: String, to period: String) async throws -> BudgetCopyResult {
        let expected = session
        let preview = BudgetLimits(budgets, bookID: bookID, period: source).amounts
        do {
            try await copyBudgets(bookId: bookID, sourcePeriod: source, period: period)
        } catch let failure as Failure {
            try await refreshBudgets(after: failure, in: bookID, session: expected)
            // 刷新无法证明是哪位家人设置的预算，不能误发复制回执。
            if !BudgetLimits(budgets, bookID: bookID, period: period).isEmpty { return .refreshed }
            if BudgetLimits(budgets, bookID: bookID, period: source).isEmpty {
                throw Failure("上期预算已移除，可直接设置本期预算。")
            }
            if preview != BudgetLimits(budgets, bookID: bookID, period: source).amounts {
                throw Failure("上期预算已变化，本次未复制。请核对最新限额后再复制。")
            }
            throw Failure("还没查到本期预算，请稍后再试。")
        }
        guard let message = BudgetLimits(budgets, bookID: bookID, period: period).copyMessage else {
            throw Failure.invalidResponse
        }
        return .copied(message)
    }
}
