import Foundation

// 同一次预算复制在核对结果前复用请求标识。
extension Store {
    func copyBudgets(bookId: String, sourcePeriod: String, period: String) async throws {
        struct CopyRequest: Encodable {
            let id, bookId, sourcePeriod, period: String
            var expectedAmounts: [String: Int]?
            var expectedVersion: UUID?
        }

        guard currentBook?.id == bookId else { throw Failure("账本已切换，请重新选择预算") }
        let key = bookId + "/" + period
        let id = pendingCopies[key] ?? UUID().uuidString.lowercased()
        let preview = BudgetLimits(budgets, bookID: bookId, period: sourcePeriod).amounts
        var request = CopyRequest(id: id, bookId: bookId, sourcePeriod: sourcePeriod, period: period,
                                  expectedAmounts: preview)
        var body = try JSONEncoder().encode(request)
        // 超长分类清单改用同一快照的版本，避免超过接口的 16 KiB 请求上限。
        if body.count > 16_384 {
            guard let version = snapshot?.version else { throw Failure("分类过多，请升级家庭服务器后复制。") }
            request.expectedAmounts = nil
            request.expectedVersion = version
            body = try JSONEncoder().encode(request)
        }
        pendingCopies[key] = id
        do {
            try await syncWorkspace("workspace/budgets/copy", "POST", body) { next in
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
