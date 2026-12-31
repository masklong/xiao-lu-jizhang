import Foundation

// 同一次预算复制在核对结果前复用请求标识。
extension Store {
    func copyBudgets(bookId: String, sourcePeriod: String, period: String) async throws {
        guard currentBook?.id == bookId else { throw Failure("账本已切换，请重新选择预算") }
        let key = bookId + "/" + period
        let id = pendingCopies[key] ?? UUID().uuidString.lowercased()
        let preview = BudgetLimits(budgets, bookID: bookId, period: sourcePeriod).amounts
        let operation = LedgerOperation.copy(id: id, bookId: bookId, source: sourcePeriod, period: period, amounts: preview)
        pendingCopies[key] = id
        do {
            try await syncWorkspace(operation) { next in
                let source = BudgetLimits(next.budgets, bookID: bookId, period: sourcePeriod).amounts
                let copied = BudgetLimits(next.budgets, bookID: bookId, period: period).amounts
                guard !source.isEmpty, preview == source, source == copied else { throw Failure.invalidResponse }
            }
        } catch let error as Failure where error.status == 409 {
            // 另一位成员可能在我们刷新前已删除整批结果。确认冲突后只允许用户发起新操作。
            if pendingCopies[key] == id { pendingCopies[key] = nil }
            throw error
        }
    }
}
