import Foundation

extension Store {
    var hasLoadedEntries: Bool { workspace != nil }
    var books: [LedgerBook] { workspace?.books ?? [] }
    var accounts: [LedgerAccount] { workspace?.accounts ?? [] }
    var movements: [LedgerMovement] { workspace?.movements ?? [] }
    var allEntries: [Entry] { workspace?.entries ?? [] }
    var currentBook: LedgerBook? { workspace?.book(preferred: session?.selectedBookID) }

    var entries: [Entry] {
        guard let id = currentBook?.id else { return [] }
        return allEntries.filter { $0.bookId == id }
    }

    var budgets: [LedgerBudget] {
        guard let id = currentBook?.id else { return [] }
        return workspace?.budgets.filter { $0.bookId == id } ?? []
    }

    // 服务端一次返回全部受影响的记录。确认写入目标、值和修订号后才允许关闭编辑页。
    private func write<T: WorkspaceResource>(_ value: T, in collection: KeyPath<LedgerWorkspace, [T]>,
                                              deleting: Bool = false, select: String? = nil) async throws {
        guard UUID(uuidString: value.id) != nil, value.revision >= 0, !deleting || value.revision > 0 else {
            throw Failure("记录标识或版本有误，请刷新后重试")
        }
        let creating = value.revision == 0
        let path = "workspace/" + T.path + (creating ? "" : "/" + value.id)
        let method = creating ? "POST" : "PUT"
        let body = deleting ? nil : try JSONEncoder().encode(value)
        let next: LedgerWorkspace = try await request(path, deleting ? "DELETE" : method, body,
                                                      revision: creating ? nil : value.revision)
        let saved = next[keyPath: collection].first { $0.id == value.id }
        if deleting {
            guard saved == nil else { throw Failure.invalidResponse }
        } else {
            guard let saved, saved.revision > value.revision else { throw Failure.invalidResponse }
            var expected = value.snapshotValue
            expected.revision = saved.revision
            guard saved == expected else { throw Failure.invalidResponse }
        }
        try apply(next, selecting: select)
    }

    func saveBook(_ book: LedgerBook) async throws {
        try await write(book, in: \.books, select: book.revision == 0 ? book.id : nil)
    }

    func deleteBook(_ book: LedgerBook) async throws {
        try await write(book, in: \.books, deleting: true)
    }

    func saveAccount(_ account: LedgerAccount) async throws {
        try await write(account, in: \.accounts)
    }

    func deleteAccount(_ account: LedgerAccount) async throws {
        try await write(account, in: \.accounts, deleting: true)
    }

    func saveMovement(_ movement: LedgerMovement) async throws {
        try await write(movement, in: \.movements)
    }

    func deleteMovement(_ movement: LedgerMovement) async throws {
        try await write(movement, in: \.movements, deleting: true)
    }

    func saveBudget(_ budget: LedgerBudget) async throws {
        try await write(budget, in: \.budgets)
    }

    func deleteBudget(_ budget: LedgerBudget) async throws {
        try await write(budget, in: \.budgets, deleting: true)
    }

    func copyBudgets(id: String, bookId: String, sourcePeriod: String, period: String) async throws {
        let body = try JSONEncoder().encode(["id": id, "bookId": bookId, "sourcePeriod": sourcePeriod, "period": period])
        let next: LedgerWorkspace = try await request("workspace/budgets/copy", "POST", body)
        let source = next.budgets.filter { $0.bookId == bookId && $0.period == sourcePeriod }
        let copied = next.budgets.filter { $0.bookId == bookId && $0.period == period }
        guard !source.isEmpty, source.count == copied.count, source.allSatisfy({ item in
            copied.contains { $0.category == item.category && $0.amount == item.amount }
        }) else { throw Failure.invalidResponse }
        try apply(next)
    }

    func change(_ item: Entry, method: String) async throws {
        guard item.validFields, let destination = item.bookId, UUID(uuidString: destination) != nil else {
            throw Failure("请检查账本、金额、日期、分类和备注")
        }
        let path: String
        let revision: Int?
        switch method {
        case "POST":
            path = "workspace/entries"
            revision = nil
        case "PUT", "DELETE":
            guard let version = item.revision, version > 0 else { throw Failure("版本信息缺失，请刷新后重试") }
            path = "workspace/entries/" + item.id
            revision = version
        default:
            throw Failure("不支持此操作")
        }
        let body = method == "DELETE" ? nil : try JSONEncoder().encode(item)
        let next: LedgerWorkspace = try await request(path, method, body, revision: revision)
        let saved = next.entries.first { $0.id == item.id }
        if method == "DELETE" {
            guard saved == nil else { throw Failure.invalidResponse }
        } else {
            guard let saved, saved.amount == item.amount, saved.kind == item.kind,
                  saved.category == item.category, saved.date == item.date, saved.note == item.note,
                  saved.bookId == destination, saved.accountId == item.accountId,
                  let savedVersion = saved.revision, savedVersion > (revision ?? 0) else { throw Failure.invalidResponse }
        }
        try apply(next, selecting: method == "DELETE" ? nil : destination)
    }
}
