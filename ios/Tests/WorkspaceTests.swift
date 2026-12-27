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

    func testBookChoiceSurvivesRestartButCannotCrossSessions() async throws {
        var saved: Session? = try session()
        let store = Store(load: { saved }, save: { saved = $0 })
        let workspace = fixture()
        try store.apply(workspace)
        XCTAssertEqual(store.currentBook, home)
        XCTAssertEqual(store.entries.map(\.amount), [1230])
        XCTAssertEqual(store.budgets.count, 1)
        store.selectBook(trip.id)
        let second = Store(load: { saved }, save: { saved = $0 })
        try second.apply(workspace)
        XCTAssertEqual(second.currentBook, trip)
        XCTAssertEqual(second.entries.map(\.amount), [640])
        XCTAssertTrue(second.budgets.isEmpty)
        XCTAssertEqual(AssetBalance.total(for: cash, entries: second.allEntries, movements: []), 28130)
        var archived = trip
        archived.archived = true
        archived.revision += 1
        try second.apply(LedgerWorkspace(books: [home, archived], accounts: [cash], entries: workspace.entries,
                                         budgets: workspace.budgets, movements: []))
        XCTAssertEqual(saved?.selectedBookID, home.id)
        second.selectBook(trip.id)
        XCTAssertNotNil(second.error)
        XCTAssertEqual(second.currentBook, home)
        second.leave()
        XCTAssertNil(saved)
        XCTAssertNil(second.workspace)
        XCTAssertTrue(second.accounts.isEmpty)
    }

    func testBadSnapshotsLeaveAllPriorBalancesAndRecordsIntact() async throws {
        let store = Store(load: session, save: { _ in XCTFail() })
        let good = fixture()
        try store.apply(good)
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
            XCTAssertThrowsError(try store.apply(value))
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
        try store.apply(original)
        let delta = LedgerMovement(kind: "adjustment", accountId: cash.id, amount: 1870,
                                   date: "2026-05-30", note: "", expectedBalance: 28130)
        await store.run { try await store.saveMovement(delta) }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.workspace, original)
        XCTAssertTrue(store.error?.contains("未能确认") == true)
        await store.run { try await store.saveMovement(delta) }
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(store.error?.contains("刷新") == true)
        XCTAssertEqual(store.workspace, original)
    }
}
