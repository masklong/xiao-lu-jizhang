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
}
