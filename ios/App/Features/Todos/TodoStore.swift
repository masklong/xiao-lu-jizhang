import Foundation

// 请求标识用于超时后的只读核对。同一期的最终排重由服务端按计划和到期日执行。
struct TodoCommand: Encodable {
    enum Action: String, Encodable { case create, edit, pause, resume, end, delete, complete, skip, record, reuse, undo }

    let action: Action
    let id: String
    let request = UUID().uuidString.lowercased()
    let today = LedgerDate.key(Date())
    var spec: TodoSpec?
    var due: String?
    var expense: TodoExpense?
    var date: String?
    var note: String?
    var original: String?
    var entryId: String?
    var entryRevision: Int?
    var removeEntry: Bool?

    var occurrenceID: String { id + "/" + (due ?? "") }

    func confirmed(in workspace: LedgerWorkspace, revision: Int) -> Bool {
        let todos = workspace.todos ?? TodoCollection()
        let saved = todos.plans.first { $0.id == id }
        switch action {
        case .delete: return saved == nil
        case .undo:
            guard let open = todos.reopened?.first(where: { $0.id == occurrenceID && $0.request == request }) else { return false }
            if removeEntry == true {
                return open.entryId == nil && !workspace.entries.contains { $0.id == entryId }
            }
            return open.entryId == entryId
        case .reuse:
            return workspace.entries.contains { $0.id == entryId } && todos.results.contains {
                $0.request == request && $0.id == occurrenceID && $0.action == .record && $0.entryId == entryId
            }
        case .complete, .skip, .record:
            guard let result = todos.results.first(where: { $0.request == request }),
                  result.planId == id, result.due == due, result.action.rawValue == action.rawValue else { return false }
            if action != .record { return true }
            guard let entry = workspace.entries.first(where: { $0.id == result.entryId }),
                  let expense else { return false }
            return entry.expense && entry.amount == expense.amount && entry.bookId == expense.bookId
                && entry.accountId == expense.accountId && entry.category == expense.category && entry.date == date
        default:
            guard let saved, saved.revision == revision + 1 else { return false }
            switch action {
            case .create, .edit: return saved.spec == spec
            case .pause: return saved.state == .paused
            case .resume: return saved.state == .active
            case .end: return saved.state == .ended
            default: return false
            }
        }
    }
}

extension Store {
    var todos: TodoCollection { workspace?.todos ?? TodoCollection() }

    func submitTodo(_ command: TodoCommand, revision: Int, unverified: () -> Void = {}) async throws {
        let expected = visit
        guard expected.session != nil, snapshot?.version != nil else { throw Failure("请升级记账服务并刷新后再使用待办。") }
        let data = try JSONEncoder().encode(command)
        do {
            try await syncWorkspace("workspace/todos", "POST", data, revision: revision == 0 ? nil : revision) { value in
                guard command.confirmed(in: value, revision: revision) else { throw Failure.invalidResponse }
            }
        } catch let failure as Failure where visit == expected && (failure.uncertainWrite || [404, 409, 422].contains(failure.status)) {
            do {
                try await syncWorkspace()
            } catch {
                guard visit == expected else { throw error }
                unverified()
                throw Failure("暂时无法核对结果，请联网后下拉刷新待办。")
            }
            if failure.uncertainWrite, let workspace, command.confirmed(in: workspace, revision: revision) { return }
            throw failure
        }
    }
}

// 界面只投影待办的变化。金额、账户、流水与系统通知始终以已核验的快照为准。
struct TodoChange: Identifiable, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.command.request == rhs.command.request }

    let item: TodoOccurrence
    let command: TodoCommand
    var id: String { item.id }

    func project(into value: inout TodoCollection) {
        if command.action == .undo {
            value.results.removeAll { $0.request == command.original }
            return
        }
        guard !value.handled.contains(id) else { return }
        value.reopened?.removeAll { $0.id == id }
        let action: TodoResult.Action
        switch command.action {
        case .skip: action = .skip
        case .reuse: action = .record
        default: action = .complete
        }
        value.results.insert(TodoResult(planId: item.plan.id, due: item.due, title: item.plan.spec.title,
                                        author: "正在同步", request: command.request, action: action,
                                        finishedAt: Int(Date().timeIntervalSince1970), entryId: command.entryId), at: 0)
    }
}

extension Store {
    var displayedTodos: TodoCollection {
        var value = todos
        for change in todoQueue { change.project(into: &value) }
        return value
    }

    func retainedEntry(for id: String) -> Entry? {
        guard let entry = todos.reopened?.first(where: { $0.id == id })?.entryId else { return nil }
        return snapshot?.entriesByID[entry]
    }

    func todoLocked(_ id: String) -> Bool {
        todoQueue.contains { $0.id == id } || todoChecks.contains { $0.id == id }
    }

    // 先接收本地操作，再串行提交。每个期次只允许一个在途请求，不因动画结束而重发。
    @discardableResult
    func stageTodo(_ command: TodoCommand, for item: TodoOccurrence) -> Bool {
        guard session != nil, command.occurrenceID == item.id, !todoLocked(item.id),
              !busy || !todoQueue.isEmpty, todos.plans.contains(item.plan) else { return false }
        if command.action == .undo {
            guard todos.results.contains(where: { $0.id == item.id && $0.request == command.original }) else { return false }
        } else {
            guard !todos.handled.contains(item.id) else { return false }
        }
        todoQueue.append(TodoChange(item: item, command: command))
        guard todoQueue.count == 1 else { return true }
        Task {
            await self.runSaving(todoRequest: command.request) {
                while let change = self.todoQueue.first {
                    do {
                        try await self.submitTodo(change.command, revision: change.item.plan.revision) {
                            self.todoChecks.append(change)
                        }
                    } catch {
                        guard self.todoQueue.first == change else { return }
                        self.todoRollback = change
                        self.error = (error as? Failure)?.message ?? "操作未完成，请刷新核对。"
                    }
                    guard self.todoQueue.first?.command.request == change.command.request else { return }
                    self.todoQueue.removeFirst()
                }
            }
        }
        return true
    }

    func resolveTodoChecks(in value: LedgerWorkspace) {
        let matches = todoChecks.filter { $0.command.confirmed(in: value, revision: $0.item.plan.revision) }
        todoNotice = "待办核对完成，已确认 \(matches.count) / \(todoChecks.count) 项，请以最新记录为准。"
        todoChecks.removeAll()
    }
}
