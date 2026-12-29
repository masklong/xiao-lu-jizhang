import XCTest
@testable import FamilyLedger

@MainActor
final class EntryRecoveryTests: XCTestCase {
    private let home = LedgerBook(name: "日常", icon: "house", primary: true, revision: 1)
    private let travel = LedgerBook(name: "旅行", icon: "airplane", revision: 1)
    private let card = LedgerAccount(name: "工资卡", kind: "bank", opening: 0, revision: 1)

    private func session() throws -> Session {
        Session(base: try Session.apiBase("https://ledger.example.test"),
                token: String(repeating: "x", count: 43), code: String(repeating: "A", count: 20))
    }

    private func snapshot(_ rows: [Entry] = []) -> LedgerWorkspace {
        LedgerWorkspace(books: [home, travel], accounts: [card], entries: rows, budgets: [], movements: [])
    }

    private func record(_ id: String = UUID().uuidString, amount: Int = 1000, revision: Int = 1) -> Entry {
        Entry(id: id, amount: amount, kind: "expense", category: "餐饮", date: "2026-12-01",
              note: "午饭", author: "家人", revision: revision, bookId: travel.id, accountId: card.id)
    }

    private func response(_ request: URLRequest, _ workspace: LedgerWorkspace) throws -> (Data, URLResponse) {
        let http = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                httpVersion: nil, headerFields: ["Content-Type":"application/json"]))
        return (try JSONEncoder().encode(workspace), http)
    }

    func testValidationSeparatesSyntaxPrecisionRangeAndZero() async {
        XCTAssertNil(LedgerMoney.inputError(""))
        XCTAssertNil(LedgerMoney.inputError("0.00", allowZero: true))
        XCTAssertEqual(LedgerMoney.cents("12,3"), 1230)
        for (raw, message) in [("0", "大于零"), ("123.123", "小数"), ("10000000000", "整数"), ("1e2", "数字")] {
            XCTAssertTrue(LedgerMoney.inputError(raw)?.contains(message) == true)
            XCTAssertNil(LedgerMoney.cents(raw))
        }
    }

    func testDraftCategoriesResetAndDifferenceAreLocal() async throws {
        let original = record()
        let draft = EntryDraft(entry: original, date: try XCTUnwrap(LedgerDate.date(original.date)), bookId: travel.id)
        var form = EntryForm(draft)
        form.category = "交通"
        form.expense = false
        form.category = "奖金"
        form.expense = true
        XCTAssertEqual(form.category, "交通")
        form.expense = false
        XCTAssertEqual(form.category, "奖金")
        form = EntryForm(draft)
        form.bookId = home.id
        XCTAssertTrue(form.impact(comparedTo: original)?.contains("账户余额不变") == true)
        form.accountId = nil
        XCTAssertTrue(form.impact(comparedTo: original)?.contains("原账户余额将还原") == true)
        var unlinked = original
        unlinked.accountId = nil
        form.accountId = card.id
        XCTAssertTrue(form.impact(comparedTo: unlinked)?.contains("计入所选账户") == true)
        form.amount = "22.55"
        form.note = "家人 · 午饭"
        form.date = try XCTUnwrap(LedgerDate.date("2026-12-03"))
        let newer = record(original.id, amount: 1100, revision: 2)
        let changes = EntryChange.differences(form: form, latest: newer, workspace: snapshot([newer]))
        XCTAssertEqual(changes.map(\.id), ["金额", "日期", "备注", "账本"])
        XCTAssertEqual(changes.first?.local, "¥22.55")
        XCTAssertEqual(changes.first?.latest, "¥11.00")
        form = EntryForm(draft)
        XCTAssertEqual(form.record(for: draft), original.snapshotValue)
    }

    func testArchivedLinkCanBeKeptButCannotBeNewlyAssigned() async throws {
        var archived = card
        archived.archived = true
        let previous = record()
        let draft = EntryDraft(entry: previous, date: try XCTUnwrap(LedgerDate.date(previous.date)), bookId: travel.id)
        let data = LedgerWorkspace(books: [home, travel], accounts: [archived], entries: [previous], budgets: [], movements: [])
        var form = EntryForm(draft)
        form.note = "仅改备注"
        XCTAssertNil(form.invalidLink(original: previous, in: data))
        XCTAssertNotNil(form.invalidLink(original: nil, in: data))
        form.accountId = nil
        XCTAssertNil(form.invalidLink(original: nil, in: data))
        XCTAssertEqual(form.note, "仅改备注")
        XCTAssertEqual(form.amount, "10.00")
        let visible = previous.deletionMessage(accounts: [card], hidden: false)
        for key in ["2026-12-01", "餐饮", "10.00", "工资卡", "增加"] { XCTAssertTrue(visible.contains(key)) }
        XCTAssertFalse(previous.deletionMessage(accounts: [card], hidden: true).contains("10.00"))
        var unlinked = previous
        unlinked.accountId = nil
        XCTAssertFalse(unlinked.deletionMessage(accounts: [card], hidden: false).contains("余额"))
    }

    func testRepeatUsesFreshIdentityAndNeverCopiesMoneyOrArchivedAccounts() async throws {
        let original = record()
        let today = try XCTUnwrap(LedgerDate.date("2026-12-17"))
        let draft = try XCTUnwrap(EntryDraft.repeating(original, in: travel, accounts: [card], today: today))
        var form = EntryForm(draft)
        XCTAssertNil(form.record(for: draft))
        XCTAssertFalse(form.hasChanges(from: draft))
        XCTAssertEqual(form.accountId, card.id)
        XCTAssertEqual(form.note, original.note)
        XCTAssertEqual(form.category, original.category)
        form.amount = "2.50"
        let item = try XCTUnwrap(form.record(for: draft))
        XCTAssertNotEqual(item.id, original.id)
        XCTAssertEqual(item.date, "2026-12-17")
        XCTAssertEqual(item.revision, 0)
        XCTAssertNil(item.author)
        XCTAssertEqual(item.amount, 250)
        var archived = card
        archived.archived = true
        let unlinked = try XCTUnwrap(EntryDraft.repeating(original, in: travel, accounts: [archived]))
        XCTAssertNil(EntryForm(unlinked).accountId)
        XCTAssertNil(EntryDraft.repeating(original, in: home, accounts: []))
    }

    func testNoChangesAfterReformatOrSwitchingBack() async throws {
        let original = record()
        let draft = EntryDraft(entry: original, date: try XCTUnwrap(LedgerDate.date(original.date)), bookId: travel.id)
        var form = EntryForm(draft)
        form.amount = "10"
        form.expense = false
        form.category = "奖金"
        form.expense = true
        form.date.addTimeInterval(60)
        XCTAssertFalse(form.hasChanges(from: draft))
        form.amount = ""
        XCTAssertTrue(form.hasChanges(from: draft))
    }

    func testAutomaticCheckFailureKeepsOriginalRequestForReadOnlyRetry() async throws {
        let original = record()
        var calls = [String]()
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if calls.count <= 2 { throw URLError(.timedOut) }
            return try self.response(request, self.snapshot())
        }
        try store.apply(WorkspaceSnapshot(snapshot([original])))
        let submission = EntrySubmission(item: original, deleting: true)
        let result = try await submission.submit(in: store)
        XCTAssertEqual(result, .pending(submission))
        XCTAssertEqual(calls, ["DELETE", "GET"])
        XCTAssertEqual(store.allEntries, [original])
        XCTAssertNil(store.error)
        let checked = try await submission.check(in: store)
        XCTAssertEqual(checked, .confirmed)
        XCTAssertEqual(calls, ["DELETE", "GET", "GET"])
        XCTAssertTrue(store.allEntries.isEmpty)
    }

    func testRejectedNewIDCannotLoopWhenAlreadyDeleted() async throws {
        var calls = [String]()
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if request.httpMethod == "POST" {
                let http = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 409,
                                                        httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
                return (Data("{}".utf8), http)
            }
            return try self.response(request, self.snapshot())
        }
        let submission = EntrySubmission(item: record(revision: 0).snapshotValue, deleting: false)
        let outcome = try await submission.submit(in: store)
        XCTAssertEqual(outcome, .retired)
        XCTAssertEqual(calls, ["POST", "GET"])
    }

    func testTimeoutChecksOnlyOriginalIDWithNoReplay() async throws {
        let draft = EntryDraft(entry: nil, date: try XCTUnwrap(LedgerDate.date("2026-12-01")), bookId: travel.id)
        var form = EntryForm(draft)
        form.amount = "10.00"
        form.note = "午饭"
        form.accountId = card.id
        let item = try XCTUnwrap(form.record(for: draft))
        let submission = EntrySubmission(item: item, deleting: false)
        var calls = [String]()
        var rows = [record()]
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if calls.count == 1 { throw URLError(.timedOut) }
            return try self.response(request, self.snapshot(rows))
        }
        await store.runSaving { try await store.write(item) }
        XCTAssertEqual(calls, ["POST"])
        let missing = try await submission.check(in: store)
        XCTAssertEqual(missing, .missing)
        XCTAssertEqual(form.record(for: draft)?.id, item.id)
        rows = [record(item.id)]
        let found = try await submission.check(in: store)
        XCTAssertEqual(found, .confirmed)
        let rejected = EntrySubmission(item: item, deleting: false, rejected: true)
        let sameValue = try await rejected.check(in: store)
        XCTAssertEqual(sameValue, .conflict(rows[0]))
        let edited = record(item.id, amount: 3000, revision: 2)
        rows = [edited]
        let conflict = try await submission.check(in: store)
        XCTAssertEqual(conflict, .conflict(edited))
        rows = []
        let deletion = try await EntrySubmission(item: edited, deleting: true).check(in: store)
        XCTAssertEqual(deletion, .confirmed)
        XCTAssertEqual(calls, ["POST", "GET", "GET", "GET", "GET", "GET"])
    }

    func testFallbackNotificationAndStaleRefreshAreScopedToSession() async throws {
        var login = try session()
        login.selectedBookID = travel.id
        var archived = travel
        archived.archived = true
        var fail = true
        let data = LedgerWorkspace(books: [home, archived], accounts: [], entries: [], budgets: [], movements: [])
        let store = Store(load: { login }, save: { _ in }) { request in
            if fail { throw URLError(.notConnectedToInternet) }
            return try self.response(request, data)
        }
        try store.apply(WorkspaceSnapshot(snapshot()))
        let good = try XCTUnwrap(store.lastSync)
        await store.refresh()
        XCTAssertTrue(store.refreshFailed)
        XCTAssertEqual(store.lastSync, good)
        XCTAssertEqual(store.currentBook, travel)
        fail = false
        await store.refresh()
        XCTAssertFalse(store.refreshFailed)
        XCTAssertEqual(store.currentBook, home)
        XCTAssertTrue(store.bookNotice?.contains("归档") == true)
        store.bookNotice = nil
        await store.refresh()
        XCTAssertNil(store.bookNotice)
        store.leave()
        XCTAssertNil(store.lastSync)
    }

    func testCancelFirstReadPropagatesAndRequiresExplicitRetry() async throws {
        let started = expectation(description: "请求开始")
        var calls = 0
        var cancelled = false
        let store = Store(load: session, save: { _ in XCTFail() }) { request in
            calls += 1
            if calls == 1 {
                started.fulfill()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { cancelled = Task.isCancelled }
            }
            // 模拟取消后仍到达的成功响应。
            return try self.response(request, self.snapshot())
        }
        let read = Task { await store.refresh() }
        await fulfillment(of: [started], timeout: 2)
        store.cancelInitialRead()
        await read.value
        XCTAssertTrue(cancelled)
        XCTAssertTrue(store.initialCancelled)
        XCTAssertNil(store.initialRead)
        XCTAssertNil(store.workspace)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.busy)
        XCTAssertEqual(calls, 1)
        await store.refresh()
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(store.initialCancelled)
        XCTAssertNotNil(store.workspace)
    }

    func testSaveProgressIsDelayedAndDoesNotQueueDuplicate() async throws {
        let store = Store(load: session, save: { _ in XCTFail() })
        var writes = 0
        await store.runSaving {
            writes += 1
            XCTAssertFalse(store.slowOperation)
            await store.runSaving { writes += 1 }
            try await Task.sleep(for: .milliseconds(480))
            XCTAssertTrue(store.slowOperation)
            XCTAssertTrue(store.saving)
            throw Failure("中断")
        }
        XCTAssertEqual(writes, 1)
        XCTAssertFalse(store.slowOperation)
        XCTAssertFalse(store.busy)
        XCTAssertFalse(store.saving)
    }
}
