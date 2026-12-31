import Foundation

// 当前访问的乐观更新、待核对请求和反馈必须整体释放。
struct TodoState {
    var standalone: TodoCollection?
    var queue: [TodoChange] = []
    var checks: [TodoChange] = []
    var rollback: TodoChange?
    var notice: String?
}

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
        confirmed(todos: workspace.todos ?? TodoCollection(), entries: workspace.entries, revision: revision)
    }

    func confirmed(todos: TodoCollection, entries: [Entry], revision: Int) -> Bool {
        let saved = todos.plans.first { $0.id == id }
        switch action {
        case .delete: return saved == nil
        case .undo:
            guard let open = todos.reopened?.first(where: { $0.id == occurrenceID && $0.request == request }) else { return false }
            if removeEntry == true {
                return open.entryId == nil && !entries.contains { $0.id == entryId }
            }
            return open.entryId == entryId
        case .reuse:
            return entries.contains { $0.id == entryId } && todos.results.contains {
                $0.request == request && $0.id == occurrenceID && $0.action == .record && $0.entryId == entryId
            }
        case .complete, .skip, .record:
            guard let result = todos.results.first(where: { $0.request == request }),
                  result.planId == id, result.due == due, result.action.rawValue == action.rawValue else { return false }
            if action != .record { return true }
            guard let entry = entries.first(where: { $0.id == result.entryId }),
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
    var todos: TodoCollection { todoState.standalone ?? workspace?.todos ?? TodoCollection() }

    // 无财务权限的待办没有伪造的主账本和版本，只按计划修订和办理请求核对结果。
    func syncTasks(_ command: TodoCommand? = nil, revision: Int = 0) async throws {
        struct Tasks: Decodable { let todos: TodoCollection }
        guard allows(.todos), !allows(.read) else { throw Failure("待办权限已变化。") }
        let expected = visit
        let body = try command.map { try JSONEncoder().encode($0) }
        let data = try await response("todos", command == nil ? "GET" : "POST", body, revision: revision > 0 ? revision : nil)
        guard visit == expected else { throw CancellationError() }
        guard let result = try? JSONDecoder().decode(Tasks.self, from: data), result.todos.valid,
              result.todos.plans.allSatisfy({ $0.spec.expense == nil }),
              result.todos.results.allSatisfy({ $0.entryId == nil }),
              result.todos.reopened?.allSatisfy({ $0.entryId == nil }) != false else { throw Failure.invalidResponse }
        todoState.standalone = result.todos
        TodoReminders.shared.update(result.todos, space: reminderSpace, visit: expected.id)
        if !todoState.checks.isEmpty {
            let count = todoState.checks.filter { $0.command.confirmed(todos: todos, entries: [], revision: $0.item.plan.revision) }.count
            todoState.notice = "本次核对已确认 \(count) 项，请查看最新待办。"
            todoState.checks.removeAll()
        }
        if let command, !command.confirmed(todos: todos, entries: [], revision: revision) { throw Failure.invalidResponse }
    }

    func submitTodo(_ command: TodoCommand, revision: Int, unverified: () -> Void = {}) async throws {
        let expected = visit
        guard hasSpace, snapshot?.version != nil || todoState.standalone != nil else { throw Failure("请升级记账服务并刷新后再使用待办。") }
        do {
            if todoState.standalone != nil {
                try await syncTasks(command, revision: revision)
                return
            }
            try await syncWorkspace(.todo(command, revision: revision)) { value in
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
            if failure.uncertainWrite, command.confirmed(todos: todos, entries: allEntries, revision: revision) { return }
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
        for change in todoState.queue { change.project(into: &value) }
        return value
    }

    func retainedEntry(for id: String) -> Entry? {
        guard let entry = todos.reopened?.first(where: { $0.id == id })?.entryId else { return nil }
        return snapshot?.entriesByID[entry]
    }

    func todoLocked(_ id: String) -> Bool {
        todoState.queue.contains { $0.id == id } || todoState.checks.contains { $0.id == id }
    }

    // 先接收本地操作，再串行提交。每个期次只允许一个在途请求，不因动画结束而重发。
    @discardableResult
    func stageTodo(_ command: TodoCommand, for item: TodoOccurrence) -> Bool {
        guard hasSpace, command.occurrenceID == item.id, !todoLocked(item.id),
              !busy || !todoState.queue.isEmpty, todos.plans.contains(item.plan) else { return false }
        if command.action == .undo {
            guard todos.results.contains(where: { $0.id == item.id && $0.request == command.original }) else { return false }
        } else {
            guard !todos.handled.contains(item.id) else { return false }
        }
        todoState.queue.append(TodoChange(item: item, command: command))
        guard todoState.queue.count == 1 else { return true }
        Task {
            await self.runSaving(todoRequest: command.request) {
                while let change = self.todoState.queue.first {
                    do {
                        try await self.submitTodo(change.command, revision: change.item.plan.revision) {
                            self.todoState.checks.append(change)
                        }
                    } catch {
                        guard self.todoState.queue.first == change else { return }
                        self.todoState.rollback = change
                        self.error = (error as? LocalIssue)?.message ?? (error as? Failure)?.message ?? "操作未完成，请刷新核对。"
                    }
                    guard self.todoState.queue.first?.command.request == change.command.request else { return }
                    self.todoState.queue.removeFirst()
                }
            }
        }
        return true
    }

    func resolveTodoChecks(in value: LedgerWorkspace) {
        let matches = todoState.checks.filter { $0.command.confirmed(in: value, revision: $0.item.plan.revision) }
        todoState.notice = "待办核对完成，已确认 \(matches.count) / \(todoState.checks.count) 项，请以最新记录为准。"
        todoState.checks.removeAll()
    }
}
