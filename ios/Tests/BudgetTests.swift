import XCTest
@testable import FamilyLedger

final class BudgetTests: XCTestCase {
    private let book = UUID().uuidString
    private let other = UUID().uuidString

    private func entry(_ amount: Int, _ category: String, income: Bool = false, elsewhere: Bool = false) -> Entry {
        Entry(id: UUID().uuidString, amount: amount, kind: income ? "income" : "expense",
              category: category, date: "2024-02-29", note: "", author: "甲", revision: 1,
              bookId: elsewhere ? other : book)
    }

    private func budget(_ period: String, _ category: String, _ amount: Int, elsewhere: Bool = false) -> LedgerBudget {
        LedgerBudget(bookId: elsewhere ? other : book, period: period, category: category, amount: amount, revision: 1)
    }

    func testTotalsExcludeIncomeAndOtherBooksWithoutDoubleCounting() throws {
        let today = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: today))
        let year = try XCTUnwrap(ReportPeriod(.year, containing: today))
        let entries = [entry(800, "餐饮"), entry(601, "交通"), entry(500, "工资", income: true),
                       entry(1000, "餐饮", elsewhere: true)]
        let limits = [budget("2024-02", "", 2000), budget("2024-02", "餐饮", 600),
                      budget("2024", "", 5000), budget("2024-02", "", 1000, elsewhere: true)]
        let summary = BudgetSummary(entries: entries, budgets: limits, bookID: book, period: month, today: today)
        XCTAssertEqual(summary.spent, 1401)
        XCTAssertEqual(summary.total?.balance, 599)
        XCTAssertEqual(summary.categoryLimits, 600)
        XCTAssertEqual(summary.remainingDays, 1)
        XCTAssertEqual(summary.categories.count, 1)
        let food = try XCTUnwrap(summary.categories.first)
        XCTAssertEqual(food.balance, -200)
        XCTAssertTrue(food.exceeded)
        XCTAssertEqual(food.dailyAvailable(days: 1), 0)
        XCTAssertFalse(summary.availableCategories.contains("餐饮"))
        let annual = BudgetSummary(entries: entries, budgets: limits, bookID: book, period: year, today: today)
        XCTAssertEqual(annual.total?.balance, 3599)
        XCTAssertTrue(annual.categories.isEmpty)
    }

    func testAvailableAmountFloorsToCentsAndIncludesToday() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-27"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let usage = BudgetUsage(budget: budget("2024-02", "", 1001), spent: 200)
        XCTAssertEqual(month.remainingDays(on: date), 3)
        XCTAssertEqual(usage.dailyAvailable(days: month.remainingDays(on: date)), 267)
        XCTAssertEqual(usage.dailyAvailable(days: 2), 400)
        XCTAssertEqual(month.remainingDays(on: try XCTUnwrap(LedgerDate.date("2024-01-31"))), 29)
        XCTAssertEqual(month.remainingDays(on: try XCTUnwrap(LedgerDate.date("2024-03-01"))), 0)
        XCTAssertNil(usage.dailyAvailable(days: 0))
    }

    func testEarlierCustomExpenseCategoriesAreAvailableWithoutChangingSpending() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-03-01"))
        let march = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let entries = [entry(10, "书籍"), entry(20, "补贴", income: true), entry(30, "徒步", elsewhere: true)]
        let summary = BudgetSummary(entries: entries, budgets: [], bookID: book, period: march)
        XCTAssertEqual(summary.spent, 0)
        XCTAssertEqual(summary.availableCategories, LedgerCategory.expenses + ["书籍"])
    }

    func testLimitExcessIgnoresActualSpendingAndKeepsTotalSeparate() throws {
        let month = try XCTUnwrap(ReportPeriod(.month, containing: XCTUnwrap(LedgerDate.date("2024-02-28"))))
        let rows = [budget("2024-02", "", 10_000), budget("2024-02", "交通", 5_000), budget("2024-02", "餐饮", 8_000)]
        let summary = BudgetSummary(entries: [entry(500, "餐饮")], budgets: rows, bookID: book, period: month)
        XCTAssertEqual(summary.limits.excess, 3_000)
        XCTAssertEqual(summary.total?.balance, 9_500)
        XCTAssertEqual(summary.total?.exceeded, false)
        let partial = BudgetSummary(entries: [], budgets: Array(rows.dropFirst()), bookID: book, period: month)
        XCTAssertEqual(partial.limits.categories.count, 2)
        XCTAssertNil(partial.total)
        XCTAssertNil(partial.limits.excess)
        XCTAssertNil(partial.previous)
    }

    func testCopyPreviewAndReceiptCountOnlyThisBookAndPeriod() throws {
        let date = try XCTUnwrap(LedgerDate.date("2026-01-10"))
        let period = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let source = [budget("2025-12", "", 50_000), budget("2025-12", "交通", 1_000),
                      budget("2025-12", "餐饮", 2_000), budget("2025-12", "居家", 3_000)]
        let unrelated = [budget("2025-12", "工资", 700, elsewhere: true), budget("2025", "", 20_000)]
        let empty = BudgetSummary(entries: [], budgets: source + unrelated, bookID: book, period: period)
        let preview = try XCTUnwrap(empty.previous)
        XCTAssertEqual(preview.period, "2025-12")
        XCTAssertEqual(preview.total?.amount, 50_000)
        XCTAssertEqual(preview.categories.map(\.amount), [1_000, 2_000, 3_000])
        XCTAssertEqual(preview.copyMessage, "已复制总预算和 3 个分类")

        let target = [budget("2026-01", "交通", 1_000)]
        let result = BudgetSummary(entries: [], budgets: source + unrelated + target, bookID: book, period: period)
        XCTAssertNil(result.previous)
        XCTAssertEqual(result.limits.copyMessage, "已复制 1 个分类")
        XCTAssertEqual(BudgetLimits([source[0]], bookID: book, period: "2025-12").copyMessage, "已复制总预算")
        XCTAssertNil(BudgetLimits([], bookID: book, period: "2025-12").copyMessage)
    }

    func testOnlyEmptyPeriodCanCopyFromImmediatePredecessor() throws {
        let date = try XCTUnwrap(LedgerDate.date("2025-01-31"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let year = try XCTUnwrap(ReportPeriod(.year, containing: date))
        let limits = [budget("2024-12", "餐饮", 1000), budget("2024", "", 2000)]
        let empty = BudgetSummary(entries: [], budgets: limits, bookID: book, period: month)
        XCTAssertEqual(empty.previousKey, "2024-12")
        let annual = BudgetSummary(entries: [], budgets: limits, bookID: book, period: year)
        XCTAssertEqual(annual.previousKey, "2024")
        let partial = BudgetSummary(entries: [], budgets: limits + [budget("2025-01", "交通", 200)],
                                    bookID: book, period: month)
        XCTAssertNil(partial.previousKey)
        let unrelated = BudgetSummary(entries: [], budgets: [budget("2024-12", "", 300, elsewhere: true),
                                                            budget("2024-11", "", 500)], bookID: book, period: month)
        XCTAssertNil(unrelated.previousKey)
    }

    func testParentLimitIncludesHistoryAndDoesNotAddChildLimitsTwice() throws {
        let period = try XCTUnwrap(ReportPeriod(.month, containing: XCTUnwrap(LedgerDate.date("2024-02-28"))))
        let records = [entry(100, "餐饮"), entry(300, "餐饮 / 早餐"), entry(50, "购物 / 食品")]
        let limits = [budget("2024-02", "", 600), budget("2024-02", "餐饮", 500),
                      budget("2024-02", "餐饮 / 早餐", 300), budget("2024-02", "餐饮 / 午餐", 250),
                      budget("2024-02", "购物 / 食品", 100)]
        let summary = BudgetSummary(entries: records, budgets: limits, bookID: book, period: period)
        XCTAssertEqual(summary.spent, 450)
        XCTAssertEqual(summary.categoryLimits, 600)
        XCTAssertNil(summary.limits.excess)
        XCTAssertEqual(summary.limits.childExcess, ["餐饮": 50])
        let spent = Dictionary(uniqueKeysWithValues: summary.categories.map { ($0.budget.category, $0.spent) })
        XCTAssertEqual(spent, ["餐饮": 400, "餐饮 / 早餐": 300, "餐饮 / 午餐": 0, "购物 / 食品": 50])
    }
}

// 用独立快照模拟家人先保存、写入丢响应和查账失败，核对请求次数与实际归属。
@MainActor
final class BudgetRecoveryTests: XCTestCase {
    private let home = LedgerBook(name: "家庭", icon: "house", primary: true, revision: 1)

    private func makeStore(_ budgets: [LedgerBudget], transport: @escaping SpaceClient.Transport) throws -> Store {
        let session = Session(base: try Session.apiBase("https://ledger.example.test"),
                              token: String(repeating: "t", count: 43), code: String(repeating: "B", count: 20))
        let store = Store(load: { session }, save: { _ in XCTFail() }, transport: transport)
        try store.apply(WorkspaceSnapshot(workspace(budgets)))
        return store
    }

    private func workspace(_ budgets: [LedgerBudget]) -> LedgerWorkspace {
        LedgerWorkspace(books: [home], accounts: [], entries: [], budgets: budgets, movements: [])
    }

    private func reply(_ request: URLRequest, _ budgets: [LedgerBudget], status: Int = 200) throws -> (Data, URLResponse) {
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                     httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
        let data = try status == 200 ? JSONEncoder().encode(workspace(budgets)) : JSONEncoder().encode(["error": "操作失败"])
        return (data, response)
    }

    func testLostSaveChecksIdentityAndAmountWithoutResubmitting() async throws {
        let draft = LedgerBudget(bookId: home.id, period: "2026-12", category: "餐饮", amount: 12000)
        for sameID in [true, false] {
            var latest = draft
            latest.revision = 1
            if !sameID { latest.id = UUID().uuidString.lowercased() }
            var calls = [String]()
            let store = try makeStore([]) { request in
                calls.append(try XCTUnwrap(request.httpMethod))
                if calls.count == 1 { throw URLError(.networkConnectionLost) }
                return try self.reply(request, [latest])
            }
            let result = try await store.saveBudget(draft, deleting: false)
            XCTAssertEqual(result, sameID ? .saved : .review)
            XCTAssertEqual(calls, ["POST", "GET"])
            XCTAssertEqual(store.budgets, [latest])
        }
    }

    func testConflictKeepsNewerBudgetAndNeverDeletesReplacement() async throws {
        let original = LedgerBudget(bookId: home.id, period: "2026-12", category: "", amount: 9000, revision: 1)
        var latest = original
        latest.revision = 2
        latest.amount = 13000
        var calls = [String]()
        let store = try makeStore([original]) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if calls.count == 1 { return try self.reply(request, [], status: 409) }
            return try self.reply(request, [latest])
        }
        let result = try await store.saveBudget(original, deleting: true)
        XCTAssertEqual(result, .review)
        XCTAssertEqual(calls, ["DELETE", "GET"])
        XCTAssertEqual(original.current(in: store.budgets), latest)
        latest.id = UUID().uuidString.lowercased()
        XCTAssertNil(original.current(in: [latest]))
    }

    func testChangedPreviewRequiresReviewAndNeverRetriesAutomatically() async throws {
        let source = LedgerBudget(bookId: home.id, period: "2026-11", category: "", amount: 20000, revision: 1)
        var latest = source
        latest.amount = 30000
        latest.revision = 2
        var calls = [String]()
        let store = try makeStore([source]) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if request.httpMethod == "POST" { return try self.reply(request, [], status: 409) }
            return try self.reply(request, [latest])
        }
        await store.run { _ = try await store.copyAndCheckBudgets(bookID: home.id, from: source.period, to: "2026-12") }
        XCTAssertTrue(store.error?.contains("上期预算已变化") == true)
        XCTAssertEqual(store.budgets, [latest])
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertTrue(store.pendingCopies.isEmpty)
    }

    func testCopyLostReplyReadsOnceAndDoesNotClaimAnotherMembersPlan() async throws {
        let source = LedgerBudget(bookId: home.id, period: "2026-11", category: "", amount: 20000, revision: 1)
        let target = LedgerBudget(bookId: home.id, period: "2026-12", category: "", amount: 18000, revision: 1)
        var calls = [String]()
        let store = try makeStore([source]) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if calls.count == 1 { throw URLError(.timedOut) }
            return try self.reply(request, [target, source])
        }
        let result = try await store.copyAndCheckBudgets(bookID: home.id, from: source.period, to: target.period)
        XCTAssertEqual(result, .refreshed)
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertEqual(store.budgets, [target, source])
        XCTAssertTrue(store.pendingCopies.isEmpty)
    }

    func testFailedCheckKeepsOriginalCopyIDUntilExplicitRetry() async throws {
        let source = LedgerBudget(bookId: home.id, period: "2026-11", category: "", amount: 20000, revision: 1)
        let target = LedgerBudget(bookId: home.id, period: "2026-12", category: "", amount: 20000, revision: 1)
        var calls = [String]()
        var ids = [String]()
        let store = try makeStore([source]) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if request.httpMethod == "GET" { return try self.reply(request, [], status: 503) }
            let data = try XCTUnwrap(request.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["expectedAmounts"] as? [String: Int], ["": 20000])
            ids.append(try XCTUnwrap(body["id"] as? String))
            if ids.count == 1 { throw URLError(.timedOut) }
            return try self.reply(request, [target, source])
        }
        do {
            _ = try await store.copyAndCheckBudgets(bookID: home.id, from: source.period, to: target.period)
            XCTFail("查账失败不能报告复制成功")
        } catch is Failure {}
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertTrue(store.refreshFailed)
        XCTAssertEqual(store.budgets, [source])
        let result = try await store.copyAndCheckBudgets(bookID: home.id, from: source.period, to: target.period)
        XCTAssertEqual(result, .copied("已复制总预算"))
        XCTAssertEqual(calls, ["POST", "GET", "POST"])
        XCTAssertEqual(ids.first, ids.last)
        XCTAssertTrue(store.pendingCopies.isEmpty)
    }
}
