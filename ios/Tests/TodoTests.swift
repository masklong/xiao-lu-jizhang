import XCTest
import UserNotifications
@testable import FamilyLedger

@MainActor
final class TodoTests: XCTestCase {
    func testCalendarBoundariesAndArrears() throws {
        var spec = TodoSpec(title: "电费", start: "2027-01-31", unit: .month)
        var plan = TodoPlan(revision: 1, spec: spec)
        XCTAssertEqual(plan.pending(today: "2027-03-05", handled: []).map(\.due),
                       ["2027-01-31", "2027-02-28", "2027-03-31"])
        plan.gaps = [.init(after: "2027-02-01", before: "2027-03-31")]
        XCTAssertEqual(plan.pending(today: "2027-03-05", handled: [plan.id + "/2027-01-31"]).map(\.due),
                       ["2027-03-31"])
        spec.start = "2028-02-29"
        spec.unit = .year
        plan = TodoPlan(revision: 1, spec: spec)
        XCTAssertEqual(plan.pending(today: "2031-03-01", handled: []).map(\.due),
                       ["2028-02-29", "2029-02-28", "2030-02-28", "2031-02-28", "2032-02-29"])
        spec.unit = .week
        spec.step = 2
        spec.end = "2028-03-28"
        plan = TodoPlan(revision: 1, spec: spec)
        XCTAssertEqual(plan.pending(today: "2028-04-10", handled: []).map(\.due),
                       ["2028-02-29", "2028-03-14", "2028-03-28"])
    }

    func testReminderContentAndOrder() throws {
        let now = try XCTUnwrap(LedgerDate.date("2027-12-30"))
        let expense = TodoExpense(bookId: UUID().uuidString, category: "交通", amount: 90000)
        let spec = TodoSpec(title: "停车费", start: "2028-01-01", unit: .month, step: 3, minute: 540, advance: 2, expense: expense)
        let first = TodoPlan(revision: 1, spec: spec)
        var later = TodoPlan(revision: 1, spec: TodoSpec(title: "体检", start: "2027-12-31", minute: 600, advance: 0))
        var todos = TodoCollection(plans: [later, first])
        let reminders = TodoReminder.upcoming(todos, space: "home", now: now)
        XCTAssertEqual(reminders.prefix(3).map(\.title), ["停车费", "体检", "停车费"])
        let alert = try XCTUnwrap(reminders.first?.request)
        let trigger = try XCTUnwrap(alert.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.day, 30)
        XCTAssertEqual(trigger.dateComponents.hour, 9)
        XCTAssertFalse(trigger.repeats)
        XCTAssertFalse(alert.content.body.contains("900"))
        XCTAssertTrue(alert.identifier.hasSuffix(first.id + "/2028-01-01"))
        let local = try XCTUnwrap(TodoReminder.upcoming(todos, space: "local", now: now).first?.request)
        XCTAssertEqual(local.identifier, "todo/local/" + first.id + "/2028-01-01")
        XCTAssertEqual(local.content.title, "本机待办提醒")
        XCTAssertFalse(local.content.body.contains(spec.title))
        XCTAssertFalse(local.content.body.contains("900"))
        later.state = .paused
        todos.plans = [later]
        XCTAssertTrue(TodoReminder.upcoming(todos, space: "home", now: now).isEmpty)
        XCTAssertFalse(todos.valid)
    }

    func testDailyReminderCapacityAndCancellation() throws {
        let now = try XCTUnwrap(LedgerDate.date("2027-01-31"))
        let spec = TodoSpec(title: "儿童保健", start: "2025-01-01", unit: .day, minute: 540, advance: 3)
        let plan = TodoPlan(revision: 1, spec: spec)
        var todos = TodoCollection(plans: [plan])
        let scheduled = TodoReminder.upcoming(todos, space: "home", now: now)
        XCTAssertEqual(scheduled.count, 60)
        XCTAssertEqual(scheduled.first?.due, "2027-02-03")
        todos.results = [TodoResult(planId: plan.id, due: "2027-02-03", title: spec.title, author: "甲",
                                    request: UUID().uuidString, action: .complete,
                                    finishedAt: Int(now.timeIntervalSince1970), entryId: nil)]
        let remaining = TodoReminder.upcoming(todos, space: "home", now: now)
        XCTAssertEqual(remaining.count, 60)
        XCTAssertEqual(remaining.first?.due, "2027-02-04")
        todos.plans[0].state = .paused
        todos.plans[0].cutoff = "2027-01-31"
        XCTAssertTrue(todos.valid)
        XCTAssertTrue(TodoReminder.upcoming(todos, space: "home", now: now).isEmpty)
    }

    func testDueMonthTotalsAndRetainedExpense() throws {
        let preset = TodoExpense(bookId: UUID().uuidString, category: "交通", amount: 90000)
        var variable = preset
        variable.amount = nil
        let monthly = TodoPlan(revision: 1, spec: TodoSpec(title: "停车费", start: "2027-01-31", unit: .month, expense: preset))
        let bill = TodoPlan(revision: 1, spec: TodoSpec(title: "电费", start: "2027-02-01", expense: variable))
        let daily = TodoPlan(revision: 1, spec: TodoSpec(title: "服药", start: "2027-02-01", unit: .day))
        let entry = Entry(id: UUID().uuidString, amount: 87000, kind: "expense", category: "交通", date: "2027-03-02", note: "")
        var data = TodoCollection(plans: [monthly, bill, daily])
        data.results = [TodoResult(planId: daily.id, due: "2027-02-02", title: "服药", author: "甲",
                                   request: UUID().uuidString, action: .skip, finishedAt: 1, entryId: nil)]
        func february() -> TodoSummary { TodoSummary(todos: data, period: "2027-02", entries: [entry.id: entry]) }
        XCTAssertEqual(february().total, 30)
        XCTAssertEqual(february().skipped, 1)
        XCTAssertEqual(february().unpaid, 90000)
        XCTAssertEqual(february().unknown, 1)
        data.reopened = [ReopenedTodo(planId: monthly.id, due: "2027-02-28", request: UUID().uuidString, entryId: entry.id)]
        XCTAssertEqual(february().unpaid, 0)
        XCTAssertEqual(february().actual, 87000)
        XCTAssertEqual(february().completed, 0)
        data.reopened = nil
        data.results.append(TodoResult(planId: monthly.id, due: "2027-02-28", title: "停车费", author: "甲",
                                       request: UUID().uuidString, action: .record, finishedAt: 2, entryId: entry.id))
        XCTAssertEqual(february().completed, 1)
        XCTAssertEqual(february().actual, 87000)
        XCTAssertEqual(TodoSummary(todos: data, period: "2027-02", entries: [:]).actual, 0)
        XCTAssertEqual(TodoSummary(todos: data, period: "2027-03-02", entries: [entry.id: entry]).history.count, 0)
    }

    private func isolatedServer() throws -> String {
        let bundle = Bundle.main
        let address = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "LedgerServer") as? String)
        try XCTSkipUnless(bundle.object(forInfoDictionaryKey: "LedgerTesting") as? String == "YES"
                          && address.hasPrefix("http://127.0.0.1:"), "需要 ios/test.sh 隔离服务")
        return address
    }

    private func drain(_ store: Store) async throws {
        for _ in 0..<500 {
            if store.todoState.queue.isEmpty { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("待办队列没有及时结束")
    }

    // 同时点两项，再分别模拟写入前断网、写入成功后响应和核对都丢失。
    func testOptimisticQueueRollbackAndUndo() async throws {
        let address = try isolatedServer()
        enum Mode { case normal, delay, offline, lose }
        var mode = Mode.normal
        var calls: [String] = []
        let store = Store(load: { nil }, save: { _ in }) { request in
            let method = request.httpMethod ?? ""
            calls.append(method)
            if mode == .offline || (mode == .lose && method == "GET") { throw URLError(.notConnectedToInternet) }
            if mode == .delay { try await Task.sleep(for: .milliseconds(100)) }
            let response = try await SpaceClient.send(request)
            if mode == .lose {
                XCTAssertEqual((response.1 as? HTTPURLResponse)?.statusCode, 200)
                throw URLError(.timedOut)
            }
            return response
        }
        try await store.enter(address, "甲", nil)
        try await store.syncWorkspace()
        let expense = TodoExpense(bookId: try XCTUnwrap(store.currentBook).id, category: "交通", amount: 90000)
        let plan = TodoPlan(spec: TodoSpec(title: "停车费", start: "2027-01-31", unit: .month, expense: expense))
        try await store.submitTodo(TodoCommand(action: .create, id: plan.id, spec: plan.spec), revision: 0)
        let items = store.todos.pending(today: "2027-03-01")
        let first = try XCTUnwrap(items.first)
        let second = try XCTUnwrap(items.dropFirst().first)
        let third = try XCTUnwrap(items.last)
        mode = .delay
        calls = []
        let record = first.command(.record, expense: expense)
        XCTAssertTrue(store.stageTodo(record, for: first))
        XCTAssertFalse(store.stageTodo(first.command(.record, expense: expense), for: first))
        XCTAssertTrue(store.stageTodo(second.command(.skip), for: second))
        XCTAssertEqual(store.displayedTodos.handled, [first.id, second.id])
        XCTAssertTrue(store.todos.handled.isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
        await store.run { XCTFail("在途请求被抢占") }
        try await drain(store)
        XCTAssertEqual(calls, ["POST", "POST"])
        XCTAssertEqual(store.todos.handled, [first.id, second.id])
        XCTAssertEqual(store.entries.map(\.amount), [90000])

        mode = .offline
        calls = []
        let failed = third.command(.record, expense: expense)
        XCTAssertTrue(store.stageTodo(failed, for: third))
        try await drain(store)
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertEqual(store.todoState.rollback?.command.request, failed.request)
        XCTAssertFalse(store.displayedTodos.handled.contains(third.id))
        XCTAssertTrue(store.todoLocked(third.id))
        XCTAssertFalse(store.stageTodo(failed, for: third))
        mode = .normal
        await store.refresh()
        XCTAssertFalse(store.todoLocked(third.id))
        XCTAssertFalse(store.todos.handled.contains(third.id))

        mode = .lose
        calls = []
        XCTAssertTrue(store.stageTodo(third.command(.record, expense: expense), for: third))
        try await drain(store)
        XCTAssertTrue(store.todoLocked(third.id))
        XCTAssertEqual(store.entries.count, 1)
        mode = .normal
        await store.refresh()
        XCTAssertEqual(calls, ["POST", "GET", "GET"])
        XCTAssertTrue(store.todos.handled.contains(third.id))
        XCTAssertFalse(store.todoLocked(third.id))
        XCTAssertEqual(store.entries.count, 2)

        let linked = try XCTUnwrap(store.todos.results.first { $0.request == record.request }?.entryId)
        let saved = try XCTUnwrap(store.entries.first { $0.id == linked })
        var undo = first.command(.undo)
        undo.original = record.request
        undo.entryId = linked
        undo.entryRevision = saved.revision
        undo.removeEntry = true
        XCTAssertTrue(store.stageTodo(undo, for: first))
        XCTAssertFalse(store.displayedTodos.handled.contains(first.id))
        XCTAssertEqual(store.entries.count, 2)
        try await drain(store)
        XCTAssertTrue(undo.confirmed(in: try XCTUnwrap(store.workspace), revision: first.plan.revision))
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertFalse(store.stageTodo(record, for: first))
    }

    // 实际服务先提交，再丢弃成功响应。只能读回核对一次，不能重放记账。
    func testLostResponseAndWorkspaceDelta() async throws {
        let address = try isolatedServer()
        var lose = false
        var calls = [String]()
        let store = Store(load: { nil }, save: { _ in }) { request in
            let result = try await SpaceClient.send(request)
            if lose {
                calls.append(request.httpMethod ?? "")
                if request.httpMethod == "POST" {
                    XCTAssertEqual((result.1 as? HTTPURLResponse)?.statusCode, 200)
                    throw URLError(.timedOut)
                }
            }
            return result
        }
        try await store.enter(address, "甲", nil)
        try await store.syncWorkspace()
        let book = try XCTUnwrap(store.currentBook)
        let account = LedgerAccount(name: "现金", kind: "cash", opening: 120000)
        try await store.write(account)
        let expense = TodoExpense(bookId: book.id, category: "交通", accountId: account.id, amount: 90000)
        let plan = TodoPlan(spec: TodoSpec(title: "停车费", start: "2027-01-31", unit: .month, step: 3, expense: expense))
        try await store.submitTodo(TodoCommand(action: .create, id: plan.id, spec: plan.spec), revision: 0)
        try await store.write(LedgerBudget(bookId: book.id, period: "2027-02", category: "", amount: 100000))
        let item = try XCTUnwrap(store.todos.pending(today: "2027-02-01").first)
        XCTAssertTrue(store.entries.isEmpty)
        let paid = try XCTUnwrap(LedgerDate.date("2027-02-01"))
        lose = true
        try await store.submitTodo(item.command(.record, expense: expense, date: paid), revision: 1)
        lose = false
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.todos.results.first?.entryId, store.entries.first?.id)
        XCTAssertEqual(store.todos.pending(today: "2027-02-01").first?.due, "2027-04-30")
        XCTAssertEqual(AssetBalance.total(for: account, entries: store.entries, movements: []), 30000)
        let period = try XCTUnwrap(ReportPeriod(.month, containing: paid))
        XCTAssertEqual(BudgetSummary(entries: store.entries, budgets: store.budgets, bookID: book.id, period: period).total?.spent, 90000)
        try await store.write(XCTUnwrap(store.entries.first), deleting: true)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(store.todos.results.count, 1)
    }
}
