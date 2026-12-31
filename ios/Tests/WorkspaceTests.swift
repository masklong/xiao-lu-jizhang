import XCTest
@testable import FamilyLedger

@MainActor
final class WorkspaceTests: XCTestCase {
    private let home = LedgerBook(name: "家庭", icon: "house.fill", primary: true, revision: 1)
    private let trip = LedgerBook(name: "旅行", icon: "airplane", revision: 1)
    private let cash = LedgerAccount(name: "钱包", kind: "cash", opening: 30000, revision: 1)

    private func session() throws -> Session {
        Session(base: try Session.apiBase("https://local.example.test"),
                token: String(repeating: "q", count: 43), code: String(repeating: "A", count: 20))
    }

    private func row(_ book: LedgerBook, amount: Int) -> Entry {
        Entry(id: UUID().uuidString, amount: amount, kind: "expense", category: "餐饮", date: "2026-05-30",
              note: "", author: "成员", revision: 1, bookId: book.id, accountId: cash.id)
    }

    private func fixture() -> LedgerWorkspace {
        let budgets = [LedgerBudget(bookId: home.id, period: "2026-05", category: "", amount: 50000, revision: 1)]
        return LedgerWorkspace(books: [home, trip], accounts: [cash],
                               entries: [row(home, amount: 1230), row(trip, amount: 640)], budgets: budgets, movements: [])
    }

    func testLostBookCreationReceiptOnlySelectsTheOriginalBook() async throws {
        let saved = fixture()
        var methods = [String]()
        let store = Store(load: session, save: { _ in }) { request in
            methods.append(try XCTUnwrap(request.httpMethod))
            if request.httpMethod == "POST" { throw URLError(.timedOut) }
            let http = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                    httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
            return (try JSONEncoder().encode(saved), http)
        }
        let other = LedgerBook(name: trip.name, icon: trip.icon)
        let duplicate = try await store.saveBook(other)
        XCTAssertFalse(duplicate)
        XCTAssertEqual(store.currentBook, home)
        var original = trip
        original.revision = 0
        let confirmed = try await store.saveBook(original)
        XCTAssertTrue(confirmed)
        XCTAssertEqual(store.currentBook, trip)
        XCTAssertEqual(methods, ["POST", "GET", "POST", "GET"])
    }

    func testBookChoiceSurvivesRestartButCannotCrossSessions() async throws {
        var saved: Session? = try session()
        let store = Store(load: { saved }, save: { saved = $0 })
        let workspace = fixture()
        try store.apply(WorkspaceSnapshot(workspace))
        XCTAssertEqual(store.currentBook, home)
        XCTAssertEqual(store.entries.map(\.amount), [1230])
        XCTAssertEqual(store.budgets.count, 1)
        store.selectBook(trip.id)
        let second = Store(load: { saved }, save: { saved = $0 })
        try second.apply(WorkspaceSnapshot(workspace))
        XCTAssertEqual(second.currentBook, trip)
        XCTAssertEqual(second.entries.map(\.amount), [640])
        XCTAssertTrue(second.budgets.isEmpty)
        XCTAssertEqual(AssetBalance.total(for: cash, entries: second.allEntries, movements: []), 28130)
        var archived = trip
        archived.archived = true
        archived.revision += 1
        let updated = LedgerWorkspace(books: [home, archived], accounts: [cash], entries: workspace.entries,
                                      budgets: workspace.budgets, movements: [])
        try second.apply(WorkspaceSnapshot(updated))
        XCTAssertEqual(saved?.selectedBookID, home.id)
        second.selectBook(trip.id)
        XCTAssertNotNil(second.error)
        XCTAssertEqual(second.currentBook, home)
        second.leave()
        XCTAssertNil(saved)
        XCTAssertNil(second.workspace)
        XCTAssertTrue(second.accounts.isEmpty)
    }

    func testAccountHistoryStaysWithItsAccountAndSnapshot() async throws {
        let card = LedgerAccount(name: "信用卡", kind: "credit", opening: -5000, revision: 1)
        let repayment = LedgerMovement(kind: "transfer", accountId: cash.id, toAccountId: card.id, amount: 1200,
                                       date: "2026-05-31", note: "", revision: 1)
        let original = fixture()
        let workspace = LedgerWorkspace(books: original.books, accounts: [cash, card], entries: original.entries,
                                        budgets: original.budgets, movements: [repayment])
        let snapshot = try WorkspaceSnapshot(workspace)
        let expected: [Decimal] = [-1200, -1230, -640]
        XCTAssertEqual(snapshot.accountHistory(for: cash).map(\.amount), expected)
        XCTAssertEqual(snapshot.accountHistory(for: cash).first?.title, "转出至 信用卡")
        XCTAssertEqual(snapshot.accountHistory(for: card).map(\.amount), [1200])
        XCTAssertEqual(snapshot.accountHistory(for: cash).map(\.amount), expected)

        // 撤销后同一个账户只能读到新快照的两条跨账本流水。
        let refreshed = try WorkspaceSnapshot(original)
        XCTAssertEqual(refreshed.accountHistory(for: cash).map(\.amount), [-1230, -640])
        XCTAssertEqual(snapshot.accountHistory(for: cash).map(\.amount), expected)
    }

    func testBadSnapshotsLeaveAllPriorBalancesAndRecordsIntact() async throws {
        let store = Store(load: session, save: { _ in XCTFail() })
        let good = fixture()
        try store.apply(WorkspaceSnapshot(good))
        let duplicate = good.budgets[0]
        var invalid = duplicate
        invalid.period = "2026-13"
        let movement = LedgerMovement(kind: "transfer", accountId: cash.id, toAccountId: cash.id, amount: 200,
                                      date: "2026-01-01", note: "", revision: 1)
        let bad: [LedgerWorkspace] = [
            .init(books: [trip], accounts: [], entries: [], budgets: [], movements: []),
            .init(books: [home], accounts: [cash], entries: good.entries, budgets: [], movements: []),
            .init(books: good.books, accounts: [], entries: good.entries, budgets: [], movements: []),
            .init(books: good.books, accounts: [cash, cash], entries: [], budgets: [], movements: []),
            .init(books: good.books, accounts: [cash], entries: [], budgets: [], movements: [movement]),
            .init(books: good.books, accounts: [cash], entries: [], budgets: [invalid], movements: []),
            .init(books: good.books, accounts: [cash], entries: [], budgets: [duplicate, duplicate], movements: [])
        ]
        for value in bad {
            XCTAssertThrowsError(try store.apply(WorkspaceSnapshot(value)))
            XCTAssertEqual(store.workspace, good)
        }
    }

    func testLostAdjustmentResponseNeverReplaysAndConflictKeepsOriginal() async throws {
        var calls = 0
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls += 1
            XCTAssertEqual(request.url?.path, "/api/workspace/movements")
            let decoded = try JSONDecoder().decode(LedgerMovement.self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(decoded.expectedBalance, 28130)
            if calls == 1 { throw URLError(.timedOut) }
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 409,
                                                         httpVersion: nil, headerFields: nil))
            return (Data(), response)
        }
        let original = fixture()
        try store.apply(WorkspaceSnapshot(original))
        let delta = LedgerMovement(kind: "adjustment", accountId: cash.id, amount: 1870,
                                   date: "2026-05-30", note: "", expectedBalance: 28130)
        await store.run { try await store.write(delta) }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.workspace, original)
        XCTAssertTrue(store.error?.contains("未能确认") == true)
        await store.run { try await store.write(delta) }
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(store.error?.contains("刷新") == true)
        XCTAssertEqual(store.workspace, original)
    }
}

extension WorkspaceTests {
    private func reply(_ request: URLRequest, _ data: Data, status: Int = 200) throws -> (Data, URLResponse) {
        let http = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
        return (data, http)
    }

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        return try XCTUnwrap(json as? [String: Any])
    }

    func testUnchangedAndIncrementalSnapshotsReuseOrInvalidateSummaries() async throws {
        let first = fixture()
        let month = try XCTUnwrap(LedgerDate.date("2026-05-01"))
        let row = self.row(home, amount: 207)
        let versions = (0..<4).map { _ in UUID().uuidString.lowercased() }
        var payload = try object(first)
        payload["version"] = versions[0]
        var headers: [String] = []
        let store = Store(load: session, save: { _ in }) { request in
            headers.append(try XCTUnwrap(request.value(forHTTPHeaderField: "X-Workspace-Version")))
            return try self.reply(request, JSONSerialization.data(withJSONObject: payload))
        }
        await store.refresh()
        let initial = try XCTUnwrap(store.snapshot)
        XCTAssertEqual(store.monthlySummary(month).spent, 1230)
        XCTAssertEqual(store.assetSummary.balances[cash.id], 28130)
        payload = ["base": versions[0], "version": versions[0]]
        await store.refresh()
        XCTAssertTrue(store.snapshot === initial)

        payload = ["base": versions[0], "version": versions[1], "entries": [try object(row)], "id": row.id]
        await store.refresh()
        XCTAssertEqual(store.entries, [row, first.entries[0]])
        XCTAssertEqual(store.monthlySummary(month).spent, 1437)
        XCTAssertEqual(store.assetSummary.balances[cash.id], 27923)
        var edit = first.entries[1]
        edit.bookId = home.id
        edit.revision = 2
        payload = ["base": versions[1], "version": versions[2], "entries": [try object(edit)],
                   "id": edit.id, "after": first.entries[0].id]
        await store.refresh()
        XCTAssertEqual(store.entries, [row, first.entries[0], edit])
        XCTAssertEqual(store.monthlySummary(month).spent, 2077)
        payload = ["base": versions[2], "version": versions[3], "entries": [], "id": row.id]
        await store.refresh()
        XCTAssertEqual(store.entries, [first.entries[0], edit])
        XCTAssertEqual(store.assetSummary.balances[cash.id], 28130)
        XCTAssertEqual(headers, ["full", versions[0], versions[0], versions[1], versions[2]])
        XCTAssertNil(store.error)
        store.leave()
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(store.monthlySummary(month).spent, 0)
    }

    func testDateChangeRetainsSameDayOrderAndAccountLinks() async throws {
        let first = fixture()
        let moved = first.entries[0]
        let newer = Entry(id: UUID().uuidString, amount: 999, kind: "expense", category: "交通", date: "2026-06-02",
                          note: "", author: "成员", revision: 1, bookId: home.id)
        let before = LedgerWorkspace(books: first.books, accounts: first.accounts, entries: [newer] + first.entries,
                                     budgets: first.budgets, movements: [])
        let base = UUID()
        let original = try WorkspaceSnapshot(before, version: base)
        var row = try object(moved)
        row["revision"] = 2
        row["date"] = newer.date
        let payload: [String: Any] = ["base": base.uuidString, "version": UUID().uuidString,
                                      "id": moved.id, "after": newer.id, "entries": [row]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let result = try await WorkspaceSnapshot.decode(data, previous: original)
        XCTAssertEqual(result.value.entries.map(\.id), before.entries.map(\.id))
        XCTAssertEqual(result.value.entries[1].date, newer.date)
        XCTAssertEqual(result.assets.balances, original.assets.balances)
        XCTAssertEqual(result.summary(for: home.id, month: try XCTUnwrap(LedgerDate.date(newer.date))).spent, 2229)
        XCTAssertEqual(original.value.entries[1].date, moved.date)
    }

    func testCancelledRecoveryDoesNotPublishOrRetry() async throws {
        let original = try WorkspaceSnapshot(fixture(), version: UUID())
        var calls = 0
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls += 1
            if calls == 1 { return try self.reply(request, Data("{}".utf8)) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Workspace-Version"), "full")
            withUnsafeCurrentTask { $0?.cancel() }
            return try self.reply(request, JSONEncoder().encode(self.fixture()))
        }
        try store.apply(original)
        await Task { await store.refresh() }.value
        XCTAssertTrue(store.snapshot === original)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.busy)
        XCTAssertEqual(calls, 2)
    }

    func testInvalidDeltaRecoversByReadingOnceWithoutRepeatingWrite() async throws {
        let original = fixture()
        let base = UUID()
        let item = original.entries[0]
        var calls = [String]()
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            let method = try XCTUnwrap(request.httpMethod)
            calls.append(method)
            let version = request.value(forHTTPHeaderField: "X-Workspace-Version")
            if method == "DELETE" {
                XCTAssertEqual(version, base.uuidString.lowercased())
                let stale: [String: Any] = ["base": UUID().uuidString, "version": UUID().uuidString,
                                            "entries": [], "id": item.id]
                return try self.reply(request, JSONSerialization.data(withJSONObject: stale))
            }
            XCTAssertEqual(request.url?.path, "/api/workspace")
            XCTAssertEqual(version, "full")
            let remaining = LedgerWorkspace(books: original.books, accounts: original.accounts,
                                            entries: [original.entries[1]], budgets: original.budgets, movements: [])
            return try self.reply(request, JSONEncoder().encode(remaining))
        }
        try store.apply(WorkspaceSnapshot(original, version: base))
        try await store.write(item, deleting: true)
        XCTAssertEqual(calls, ["DELETE", "GET"])
        XCTAssertEqual(store.allEntries, [original.entries[1]])
        XCTAssertNil(store.snapshot?.version)
    }

    func testBrokenDeltaAndFailedRecoveryPreserveOriginal() async throws {
        let prior = try WorkspaceSnapshot(fixture(), version: UUID())
        let first = prior.value.entries[0]
        var edited = prior.value.entries[1]
        edited.revision = 2
        let row = try object(edited)
        let invalid: [[String: Any]] = [
            ["entries": [row], "id": edited.id], // 同日编辑不可丢失原前驱
            ["entries": [row], "id": edited.id, "after": UUID().uuidString],
            ["entries": [row], "id": first.id],
            ["entries": [], "id": UUID().uuidString],
            ["movements": [], "budgets": []],
            ["accounts": []], ["books": [try object(home)]]
        ]
        let base = try XCTUnwrap(prior.version).uuidString.lowercased()
        var delta = Data()
        var calls = 0
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "GET")
            if calls.isMultiple(of: 2) {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Workspace-Version"), "full")
                return try self.reply(request, Data("{}".utf8))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Workspace-Version"), base)
            return try self.reply(request, delta)
        }
        try store.apply(prior)
        for part in invalid {
            delta = try JSONSerialization.data(withJSONObject: part.merging(["base": base, "version": UUID().uuidString]) { a, _ in a })
            store.error = nil
            await store.refresh()
            XCTAssertTrue(store.snapshot === prior)
            XCTAssertNotNil(store.error)
        }
        XCTAssertEqual(calls, 2 * invalid.count)
    }

    func testCopyTimeoutReusesIDUntilRefreshOrConflictConfirmsOutcome() async throws {
        let source = fixture()
        let target = LedgerBudget(bookId: home.id, period: "2026-06", category: "", amount: 50000, revision: 1)
        let copied = LedgerWorkspace(books: source.books, accounts: source.accounts, entries: source.entries,
                                     budgets: [target] + source.budgets, movements: [])
        var ids: [String] = []
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            if request.httpMethod == "GET" {
                return try self.reply(request, JSONEncoder().encode(ids.count == 1 ? copied : source))
            }
            if request.httpMethod == "DELETE" {
                return try self.reply(request, JSONEncoder().encode(source))
            }
            let data = try XCTUnwrap(request.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["expectedAmounts"] as? [String: Int], ["": 50000])
            ids.append(try XCTUnwrap(body["id"] as? String))
            if ids.count <= 2 { throw URLError(.timedOut) }
            if ids.count == 3 { return try self.reply(request, Data("{}".utf8), status: 409) }
            return try self.reply(request, JSONEncoder().encode(copied))
        }
        try store.apply(WorkspaceSnapshot(source))
        func copy() async {
            store.error = nil
            await store.run { try await store.copyBudgets(bookId: home.id, sourcePeriod: "2026-05", period: "2026-06") }
        }
        await copy()
        XCTAssertEqual(ids.count, 1)
        XCTAssertNotNil(store.error)
        await store.refresh()
        XCTAssertEqual(store.budgets, copied.budgets)
        try await store.write(target, deleting: true)
        await copy()
        await store.refresh() // 另一成员已删掉复制结果，目标周期仍然为空
        await copy()
        XCTAssertNotNil(store.error)
        guard ids.count == 3 else { return XCTFail("复制不得自动重试") }
        XCTAssertNotEqual(ids[0], ids[1])
        XCTAssertEqual(ids[1], ids[2])
        await copy()
        XCTAssertNil(store.error)
        XCTAssertNotEqual(ids.last, ids[2])
        XCTAssertEqual(store.budgets, copied.budgets)
    }
}

extension WorkspaceTests {
    func testAllocationReadBackNeverReplaysChanges() async throws {
        let initial = fixture()
        let total = try XCTUnwrap(initial.budgets.first)
        let category = LedgerBudget(bookId: home.id, period: total.period, category: "餐饮", amount: 12345, revision: 1)
        let source = BudgetAllocation(total: total, categories: [], choices: ["餐饮"])
        let parts = [EntrySplit(category: "餐饮", amount: 12345)]
        var current = try object(initial)
        current["version"] = UUID().uuidString.lowercased()
        current["budgets"] = try [total, category].map(object)
        for conflict in [false, true] {
            var methods: [String] = []
            let store = Store(load: session, save: { _ in }) { request in
                methods.append(try XCTUnwrap(request.httpMethod))
                if request.httpMethod == "POST" {
                    XCTAssertEqual(request.url?.lastPathComponent, "allocate")
                    if conflict { return try self.reply(request, Data("{}".utf8), status: 409) }
                    throw URLError(.timedOut)
                }
                return try self.reply(request, JSONSerialization.data(withJSONObject: current))
            }
            try store.apply(WorkspaceSnapshot(initial, version: UUID()))
            await store.runSaving { try await store.allocate(source, parts: parts) }
            XCTAssertEqual(methods, ["POST", "GET"])
            XCTAssertEqual(store.budgets, [total, category])
            XCTAssertEqual(store.error != nil, conflict)
            await store.runSaving { try await store.allocate(source, parts: parts) }
            XCTAssertEqual(methods, ["POST", "GET"])
        }
    }
}
