import Foundation

extension Store {
    var workspace: LedgerWorkspace? { snapshot?.value }
    var hasLoadedEntries: Bool { snapshot != nil }
    var books: [LedgerBook] { workspace?.books ?? [] }
    var accounts: [LedgerAccount] { workspace?.accounts ?? [] }
    var movements: [LedgerMovement] { workspace?.movements ?? [] }
    var allEntries: [Entry] { workspace?.entries ?? [] }
    var currentBook: LedgerBook? { workspace?.book(preferred: session?.selectedBookID) }

    var entriesByBook: [String?: [Entry]] { snapshot?.entriesByBook ?? [:] }
    var entries: [Entry] { entriesByBook[currentBook?.id] ?? [] }
    var budgets: [LedgerBudget] { currentBook.flatMap { snapshot?.budgetsByBook[$0.id] } ?? [] }
    var assetSummary: AssetSummary { snapshot?.assets ?? AssetSummary(accounts: [], entries: [], movements: []) }

    func monthlySummary(_ month: Date) -> LedgerSummary {
        guard let snapshot, let book = currentBook else { return LedgerSummary(entries: [], month: month) }
        return snapshot.summary(for: book.id, month: month)
    }

    // 五类记录共用修订条件及回读核对，服务端维护的作者和调账前余额不参与可写字段比较。
    func write<T: WorkspaceResource>(_ value: T, deleting: Bool = false) async throws {
        if let entry = value as? Entry {
            guard entry.validFields, LedgerDate.validDay(entry.date), let book = entry.bookId,
                  UUID(uuidString: book) != nil else { throw Failure("请检查账本、金额、日期、分类和备注") }
        }
        guard UUID(uuidString: value.id) != nil, value.revision >= 0, !deleting || value.revision > 0 else {
            throw Failure("记录标识或版本有误，请刷新后重试")
        }
        let creating = value.revision == 0
        let path = "workspace/" + T.path + (creating ? "" : "/" + value.id)
        let method = creating ? "POST" : "PUT"
        let body = deleting ? nil : try JSONEncoder().encode(value)
        let selection = deleting ? nil : value.selectionAfterSave
        try await syncWorkspace(path, deleting ? "DELETE" : method, body,
                                revision: creating ? nil : value.revision, selecting: selection) { next in
            let saved = next[keyPath: T.collection].first { $0.id == value.id }
            if deleting {
                guard saved == nil else { throw Failure.invalidResponse }
                return
            }
            guard let saved, saved.revision > value.revision else { throw Failure.invalidResponse }
            var expected = value.snapshotValue
            expected.revision = saved.revision
            guard saved.snapshotValue == expected else { throw Failure.invalidResponse }
        }
    }

    // 回读只能确认同一标识的结果。同名或家人修改时保留表单，由编辑器显示冲突。
    func saveBook(_ book: LedgerBook, deleting: Bool = false) async throws -> Bool {
        let expected = session
        do {
            try await write(book, deleting: deleting)
            return true
        } catch let failure as Failure {
            guard expected != nil, session == expected,
                  failure.uncertainWrite || [404, 409, 422].contains(failure.status) else { throw failure }
            try await syncWorkspace()
            let latest = books.first { $0.id == book.id }
            if deleting && latest == nil { return true }
            if let latest, latest.revision > book.revision {
                var submitted = book
                submitted.revision = latest.revision
                if failure.uncertainWrite, !deleting, submitted == latest {
                    if book.revision == 0 && !latest.archived { selectBook(book.id) }
                    return true
                }
                if book.revision > 0 { return false }
                throw Failure("账本已存在，请返回账本列表核对。")
            }
            if latest == nil && book.revision > 0 { return false }
            if books.contains(where: { $0.id != book.id && $0.name == book.name }) { return false }
            if failure.status == 422 { throw failure }
            throw Failure("暂未查到账本变化，请核对后再试。")
        }
    }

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
