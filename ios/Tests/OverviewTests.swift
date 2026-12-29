import XCTest
@testable import FamilyLedger

final class OverviewTests: XCTestCase {
    private func record(_ amount: Int, _ category: String, _ date: String,
                        income: Bool = false, author: String = "家人", note: String = "") -> Entry {
        Entry(id: UUID().uuidString, amount: amount, kind: income ? "income" : "expense",
              category: category, date: date, note: note, author: author, revision: 1)
    }

    func testMoneyUsesWholeCents() {
        XCTAssertEqual(LedgerMoney.cents("0.01"), 1)
        XCTAssertEqual(LedgerMoney.cents("27.29"), 2729)
        XCTAssertEqual(LedgerMoney.cents(" 12,3 "), 1230)
        XCTAssertEqual(LedgerMoney.cents("100"), 10000)
        XCTAssertEqual(LedgerMoney.cents("9999999999.99"), 999_999_999_999)
        XCTAssertEqual(LedgerMoney.input(103), "1.03")
        XCTAssertEqual(LedgerMoney.input(10), "0.10")
        for text in ["", "0", "0.00", "1.001", "-1", "1.2.3", "1e3", "10000000000", "1,234.50", "NaN"] {
            XCTAssertNil(LedgerMoney.cents(text), text)
        }
    }

    func testLeapDayAndYearBoundary() throws {
        let january = try XCTUnwrap(LedgerDate.date("2024-01-31"))
        let leapDay = try XCTUnwrap(LedgerDate.shift(january, months: 1))
        XCTAssertEqual(LedgerDate.key(leapDay), "2024-02-29")
        let december = try XCTUnwrap(LedgerDate.shift(january, months: -1))
        XCTAssertEqual(LedgerDate.key(december), "2023-12-31")
        XCTAssertNil(LedgerDate.date("2023-02-29"))
    }

    func testDetailsUseEntryDateAndKeepServerOrder() throws {
        let breakfast = record(1230, "餐饮", "2024-02-01", author: "小明", note: "早餐")
        let pay = record(10000, "工资", "2024-02-29", income: true, author: "小雨")
        let ticket = record(200, "交通", "2024-02-01", author: "小明", note: "Bus")
        let month = try XCTUnwrap(LedgerDate.date("2024-02-09"))
        let summary = LedgerSummary(entries: [
            record(9900, "娱乐", "2024-01-31"), breakfast, pay, ticket, record(600, "餐饮", "2024-03-01")
        ], month: month)
        XCTAssertEqual(summary.spent, 1430)
        XCTAssertEqual(summary.income, 10000)
        XCTAssertEqual(summary.balance, 8570)
        let days = summary.days(matching: "")
        XCTAssertEqual(days.map(\.id), ["2024-02-29", "2024-02-01"])
        XCTAssertEqual(days.last?.entries, [breakfast, ticket])
        XCTAssertEqual(summary.days(matching: " 明 ").first?.entries, [breakfast, ticket])
        XCTAssertEqual(summary.days(matching: "bus").first?.entries, [ticket])
        XCTAssertEqual(summary.days(matching: "餐饮").first?.entries, [breakfast])
        XCTAssertTrue(summary.days(matching: "娱乐").isEmpty)
        XCTAssertEqual(summary.monthKey, "2024-02")
        XCTAssertEqual(summary.entryCount, 3)
        XCTAssertEqual(summary.days(matching: "  ").flatMap(\.entries), [pay, breakfast, ticket])
    }

    func testFilteredDailyTotalsPreserveMonthlyBalanceAndMatchExactCents() throws {
        var food = record(1230, "餐饮", "2024-02-01")
        food.accountId = "wallet"
        let pay = record(10000, "工资", "2024-02-01", income: true)
        let bus = record(123, "交通", "2024-02-01")
        let month = try XCTUnwrap(LedgerDate.date("2024-02-01"))
        let summary = LedgerSummary(entries: [food, pay, bus], month: month)
        let day = try XCTUnwrap(summary.days(matching: "").first)
        XCTAssertEqual(day.spent, 1353)
        XCTAssertEqual(day.income, 10000)
        XCTAssertEqual(summary.days(matching: "12.3").first?.entries, [food])
        XCTAssertEqual(summary.days(matching: "1.23").first?.entries, [bus])
        XCTAssertEqual(summary.days(matching: "钱包", accounts: ["wallet": "零钱钱包"]).first?.spent, 1230)
        XCTAssertEqual(summary.days(matching: "", scope: .income).first?.entries, [pay])
        XCTAssertEqual(summary.days(matching: "", scope: .expense).first?.income, 0)
        XCTAssertTrue(summary.days(matching: "工资", scope: .expense).isEmpty)
        XCTAssertEqual(summary.balance, 8647)
    }

    func testStatisticsSeparateIdenticalCategoryNamesAndCombineDays() throws {
        let month = try XCTUnwrap(LedgerDate.date("2024-02-28"))
        let summary = LedgerSummary(entries: [
            record(300, "其他", "2024-02-01"), record(500, "餐饮", "2024-02-16"),
            record(200, "其他", "2024-02-23", income: true), record(400, "餐饮", "2024-02-29")
        ], month: month)
        XCTAssertEqual(summary.balance, -1000)
        let expenses = summary.categories(expense: true)
        XCTAssertEqual(expenses.map(\.id), ["餐饮", "其他"])
        XCTAssertEqual(expenses.map(\.amount), [900, 300])
        XCTAssertEqual(expenses.map(\.share), [0.75, 0.25])
        let income = summary.categories(expense: false)
        XCTAssertEqual(income.map(\.amount), [200])
        XCTAssertEqual(income.first?.share, 1)
        XCTAssertTrue(LedgerSummary(entries: [], month: month).categories(expense: false).isEmpty)
    }

    func testMovingAndRemovingAnEntryUpdatesBothMonths() throws {
        let february = try XCTUnwrap(LedgerDate.date("2024-02-18"))
        let march = try XCTUnwrap(LedgerDate.date("2024-03-18"))
        let income = record(10000, "工资", "2024-03-17", income: true)
        let old = record(1230, "餐饮", "2024-03-17")
        let moved = Entry(id: old.id, amount: old.amount, kind: old.kind, category: old.category,
                          date: "2024-02-29", note: old.note, author: old.author, revision: 2)
        XCTAssertEqual(LedgerSummary(entries: [old, income], month: march).balance, 8770)
        XCTAssertEqual(LedgerSummary(entries: [moved, income], month: march).balance, 10000)
        XCTAssertEqual(LedgerSummary(entries: [moved, income], month: february).balance, -1230)
        XCTAssertEqual(LedgerSummary(entries: [income], month: february).balance, 0)
    }
}
