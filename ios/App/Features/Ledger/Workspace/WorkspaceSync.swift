import Foundation

// 快照、最近同步时间和首次读取属于同一空间，不能跨登录复用。
struct WorkspaceSync {
    fileprivate(set) var snapshot: WorkspaceSnapshot?
    fileprivate(set) var lastSync: Date?
    fileprivate(set) var refreshFailed = false
    fileprivate(set) var initialCancelled = false
    fileprivate(set) var initialRead: Task<Void, Error>?

    mutating func invalidateSnapshot() {
        snapshot = nil
    }
}

extension Store {
    var snapshot: WorkspaceSnapshot? { ledgerSync.snapshot }
    var lastSync: Date? { ledgerSync.lastSync }
    var refreshFailed: Bool { ledgerSync.refreshFailed }
    var initialCancelled: Bool { ledgerSync.initialCancelled }
    var initialRead: Task<Void, Error>? { ledgerSync.initialRead }

    func refresh() async {
        await run {
            guard session != nil else { return }
            if snapshot != nil {
                do {
                    try await syncWorkspace()
                } catch let failure as Failure where refreshFailed && (failure.interrupted || failure.status == 408 || (failure.status ?? 0) >= 500) {
                    // 保留旧数据时，网络故障只显示同步时间和重试按钮，不再叠加阻塞弹窗。
                    return
                }
                return
            }

            // 只允许取消首次读取，取消传递给 URLSession，写请求不共享这个句柄。
            ledgerSync.initialCancelled = false
            let read = Task { try await syncWorkspace() }
            ledgerSync.initialRead = read
            defer { ledgerSync.initialRead = nil }
            try await withTaskCancellationHandler {
                try await read.value
            } onCancel: {
                read.cancel()
            }
        }
    }

    func cancelInitialRead() {
        guard let initialRead, snapshot == nil else { return }
        ledgerSync.initialCancelled = true
        initialRead.cancel()
    }

    // 网络、后台解码与回读之间都可能切换会话。只有仍基于原快照的结果才允许发布。
    func syncWorkspace(_ path: String = "workspace", _ method: String = "GET", _ body: Data? = nil,
                       revision: Int? = nil, selecting: String? = nil,
                       verify: (LedgerWorkspace) throws -> Void = { _ in }) async throws {
        let previous = snapshot
        let expected = visit
        let version = previous?.version?.uuidString.lowercased()

        func decode(_ data: Data, against base: WorkspaceSnapshot?) async throws -> WorkspaceSnapshot? {
            let result = try? await WorkspaceSnapshot.decode(data, previous: base)
            guard visit == expected, previous === snapshot else { throw CancellationError() }
            if method == "GET" { try Task.checkCancellation() }
            return result
        }

        do {
            let data = try await response(path, method, body, revision: revision, version: version ?? "full")
            var next = try await decode(data, against: previous)
            if next == nil, version != nil {
                // 后续读取无法证明预算属于原复制批次，必须保留待核对请求。
                if path == "workspace/budgets/copy" { throw SpaceClient.unavailable(method) }
                let full = try await response("workspace", "GET", version: "full")
                next = try await decode(full, against: nil)
            }
            guard let next else { throw Failure.invalidResponse }
            try verify(next.value)
            try apply(next, selecting: selecting)
        } catch {
            if method == "GET", previous != nil, previous === snapshot, expected == visit,
               !(error is CancellationError), !Task.isCancelled {
                ledgerSync.refreshFailed = true
            }
            throw error
        }
    }

    func apply(_ next: WorkspaceSnapshot, selecting preferred: String? = nil) throws {
        guard let session else { throw CancellationError() }
        let value = next.value
        if next !== snapshot { ledgerSync.snapshot = next }
        ledgerSync.lastSync = Date()
        ledgerSync.refreshFailed = false
        ledgerSync.initialCancelled = false

        if !todoChecks.isEmpty {
            resolveTodoChecks(in: value)
        }

        // 刷新也能确认先前超时的复制结果。之后删除整期预算再复制应使用新请求标识。
        if !pendingCopies.isEmpty {
            for budget in value.budgets {
                pendingCopies[budget.bookId + "/" + budget.period] = nil
            }
        }

        // 当前账本被家人归档或删除时，回到主账本并清除已经失效的选择。
        let selection = preferred ?? session.selectedBookID
        if let selection, let book = value.book(preferred: selection) {
            let previous = session.selectedBookID ?? value.books.first(where: \.primary)?.id
            if book.id != previous {
                selectBook(book.id)
                if book.id != selection {
                    let reason = value.books.contains { $0.id == selection } ? "已归档" : "已删除"
                    bookNotice = "原账本" + reason + "，已切换到「" + book.name + "」"
                }
            }
        }
    }
}
