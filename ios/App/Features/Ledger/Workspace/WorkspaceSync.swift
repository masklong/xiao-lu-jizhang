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
            guard hasSpace else { return }
            if snapshot != nil {
                do {
                    if family?.access != nil { try await loadFamily() }
                    try await syncWorkspace()
                } catch let failure as Failure where snapshot != nil && (failure.interrupted || failure.status == 408 || (failure.status ?? 0) >= 500) {
                    ledgerSync.refreshFailed = true
                    // 保留旧数据时，网络故障只显示同步时间和重试按钮，不再叠加阻塞弹窗。
                    return
                }
                return
            }

            // 只允许取消首次读取，取消传递给 URLSession，写请求不共享这个句柄。
            ledgerSync.initialCancelled = false
            let read = Task { try await syncWorkspace() }
            ledgerSync.initialRead = read
            let owner = visit.id
            defer { if visit.id == owner { ledgerSync.initialRead = nil } }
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

    // 只有仍基于原访问和原快照的结果才能更新页面，切换后连失败状态也要丢弃。
    func syncWorkspace(_ operation: LedgerOperation = .read, selecting: String? = nil,
                       verify: LedgerVerification = { _ in }) async throws {
        if family == nil, session?.requiresAccess == true || (shared && session?.owner == false) {
            try await loadFamily()
        }
        if family?.access != nil && !allows(.read) {
            guard operation.reading else { throw Failure("当前家庭没有开放账本。") }
            try await loadFamily()
            if !allows(.read), allows(.todos) { try await syncTasks() }
            return
        }
        let previous = snapshot
        let expected = visit
        guard hasSpace else { throw CancellationError() }
        do {
            let repository: any LedgerRepository
            if expected.local {
                repository = try spaces.localAccess()
            } else {
                repository = RemoteLedgerRepository { request, version in
                    guard self.visit == expected else { throw CancellationError() }
                    return try await self.response(request.path, request.method, request.body,
                                                   revision: request.revision, version: version)
                } isCurrent: {
                    self.visit == expected && self.snapshot === previous
                }
            }
            let next = try await repository.execute(operation, previous: previous, verify: verify)
            guard visit == expected, previous === snapshot else { throw CancellationError() }
            if !expected.local { try await confirmAccess(expected) }
            guard previous === snapshot else { throw CancellationError() }
            if operation.reading { try Task.checkCancellation() }
            try apply(next, selecting: selecting)
        } catch {
            // 远端撤权会主动结束当前访问，保留明确的 401、410 提示。
            if expected.local, expected != visit { throw CancellationError() }
            if operation.reading, expected == visit, previous != nil, previous === snapshot,
               !(error is CancellationError), !Task.isCancelled {
                ledgerSync.refreshFailed = true
            }
            throw error
        }
    }

    func apply(_ next: WorkspaceSnapshot, selecting preferred: String? = nil) throws {
        guard hasSpace else { throw CancellationError() }
        let value = next.value
        if next !== snapshot { ledgerSync.snapshot = next }
        ledgerSync.lastSync = Date()
        ledgerSync.refreshFailed = false
        ledgerSync.initialCancelled = false

        if !todoState.checks.isEmpty {
            resolveTodoChecks(in: value)
        }

        // 刷新也能确认先前超时的复制结果。之后删除整期预算再复制应使用新请求标识。
        if !pendingCopies.isEmpty {
            for budget in value.budgets {
                pendingCopies[budget.bookId + "/" + budget.period] = nil
            }
        }

        // 当前账本被家人归档或删除时，回到主账本并清除已经失效的选择。
        let selection = preferred ?? selectedBookID
        if let selection, let book = value.book(preferred: selection) {
            let previous = selectedBookID ?? value.books.first(where: \.primary)?.id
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
