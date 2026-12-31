import XCTest
@testable import FamilyLedger

final class SplitTests: XCTestCase {
    func testDraftPrecisionAndReversal() {
        var draft = SplitDraft(total: 18640, parts: nil)
        for path in ["餐饮", "交通", "购物", "餐饮"] { draft.add(path) }
        XCTAssertNil(draft.result)
        draft.divide()
        XCTAssertEqual(draft.result?.map(\.amount), [6214, 6213, 6213])
        draft.inputs["交通"] = "70"
        XCTAssertEqual(draft.balance, -787)
        XCTAssertNil(draft.result)
        draft.fill("购物")
        XCTAssertEqual(draft.result?.map(\.amount), [6214, 7000, 5426])
        draft.remove("交通")
        XCTAssertEqual(draft.balance, 7000)
        draft.inputs["购物"] = "1.001"
        XCTAssertNil(draft.result)
        draft.fill("购物")
        XCTAssertEqual(draft.result?.map(\.amount), [6214, 12426])
    }

    func testOneEntryWithThreeShares() throws {
        let account = LedgerAccount(name: "零钱", kind: "cash", opening: 20000)
        let book = UUID().uuidString
        let parts = [EntrySplit(category: "餐饮 / 午餐", amount: 6214), EntrySplit(category: "餐饮 / 茶点", amount: 6213),
                     EntrySplit(category: "交通", amount: 6213)]
        let item = Entry(id: UUID().uuidString, amount: 18640, kind: "expense", category: parts[0].category,
                         date: "2026-05-01", note: "", author: "甲", revision: 1, bookId: book, accountId: account.id, splits: parts)
        let date = try XCTUnwrap(LedgerDate.date(item.date))
        let period = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let report = AnalysisReport(entries: [item], period: period, expense: true)
        XCTAssertEqual(report.total, 18640)
        XCTAssertEqual(report.categories.map(\.amount), [12427, 6213])
        XCTAssertEqual(report.categories.map(\.count), [1, 1])
        XCTAssertEqual(report.categories.first?.children.map(\.amount), [6214, 6213])
        XCTAssertEqual(item.share(in: "餐饮", exact: true), 0)
        XCTAssertEqual(item.share(in: "餐饮", exact: false), 12427)
        XCTAssertEqual(item.share(in: "餐饮 / 茶点", exact: true), 6213)
        XCTAssertEqual(period.filter([item], expense: true, category: "交通"), [item])
        XCTAssertEqual(AssetBalance.total(for: account, entries: [item], movements: []), 1360)
        XCTAssertTrue(EntryMatch(term: "茶点", scope: .expense, accounts: [:]).includes(item))
        let limits = ["餐饮", "餐饮 / 茶点", "交通"].map {
            LedgerBudget(bookId: book, period: period.key, category: $0, amount: 20000, revision: 1)
        }
        let budget = BudgetSummary(entries: [item], budgets: limits, bookID: book, period: period)
        XCTAssertEqual(budget.spent, 18640)
        XCTAssertEqual(budget.categories.map(\.spent), [12427, 6213, 6213])
        let draft = EntryDraft(entry: item, date: date, bookId: book)
        var form = EntryForm(draft)
        XCTAssertEqual(form.record(for: draft), item.snapshotValue)
        form.amount = "185"
        XCTAssertNil(form.record(for: draft))
        form.expense = false
        XCTAssertNil(form.record(for: draft)?.splits)
        form.expense = true
        XCTAssertEqual(form.activeSplits, parts)
        var malformed = item
        malformed.splits = [parts[1], parts[0], parts[2]]
        XCTAssertFalse(malformed.validFields)
        XCTAssertFalse(EntrySplit.valid([parts[1], parts[1]], total: 12426))
        XCTAssertFalse(EntrySplit.valid([parts[0], EntrySplit(category: "其他", amount: Int.max)], total: 1))
    }
}
