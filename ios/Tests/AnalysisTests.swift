import XCTest
@testable import FamilyLedger

final class AnalysisTests: XCTestCase {
    private func entry(_ day: String, _ category: String, _ amount: Int, income: Bool = false) -> Entry {
        Entry(id: UUID().uuidString, amount: amount, kind: income ? "income" : "expense",
              category: category, date: day, note: "", author: "甲", revision: 1)
    }

    func testCrossYearWeekStartsOnMonday() throws {
        let date = try XCTUnwrap(LedgerDate.date("2025-01-01"))
        let week = try XCTUnwrap(ReportPeriod(.week, containing: date))
        XCTAssertEqual(week.firstKey, "2024-12-30")
        XCTAssertEqual(week.lastKey, "2025-01-05")
        XCTAssertEqual(week.days, 7)
        let items = [
            entry("2024-12-29", "餐饮", 999), entry("2024-12-30", "餐饮", 100),
            entry("2025-01-05", "交通", 600), entry("2025-01-06", "交通", 999)
        ]
        let report = AnalysisReport(entries: items, period: week, expense: true)
        XCTAssertEqual(report.total, 700)
        XCTAssertEqual(report.average, 100)
        XCTAssertEqual(report.trend.map(\.amount), [100, 0, 0, 0, 0, 0, 600])
        XCTAssertEqual(LedgerDate.key(try XCTUnwrap(week.shifted(1))), "2025-01-06")
    }

    func testLeapYearMonthlyAndAnnualBreakdown() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let year = try XCTUnwrap(ReportPeriod(.year, containing: date))
        let items = [
            entry("2024-02-01", "餐饮", 100), entry("2024-02-29", "餐饮", 200),
            entry("2024-02-29", "其他", 100), entry("2024-03-01", "餐饮", 600),
            entry("2024-02-29", "其他", 3000, income: true), entry("2023-12-31", "餐饮", 300)
        ]
        let february = AnalysisReport(entries: items, period: month, expense: true)
        XCTAssertEqual(february.trend.count, 29)
        XCTAssertEqual(february.trend.first?.amount, 100)
        XCTAssertEqual(february.trend.last?.amount, 300)
        XCTAssertEqual(february.categories.map(\.id), ["餐饮", "其他"])
        XCTAssertEqual(february.categories.map(\.share), [0.75, 0.25])
        XCTAssertEqual(AnalysisReport(entries: items, period: month, expense: false).total, 3000)
        let annual = AnalysisReport(entries: items, period: year, expense: true)
        XCTAssertEqual(annual.total, 1000)
        XCTAssertEqual(year.days, 366)
        XCTAssertEqual(annual.trend.map(\.amount), [0, 400, 600, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    func testDayUsesCreationOrderAndEmptyStateIsNotAnExpense() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-03-10"))
        let day = try XCTUnwrap(ReportPeriod(.day, containing: date))
        let entries = [entry("2024-03-10", "交通", 299), entry("2024-03-10", "餐饮", 101)]
        let report = AnalysisReport(entries: entries, period: day, expense: true)
        XCTAssertEqual(report.average, 400)
        XCTAssertEqual(report.trend.map(\.amount), [101, 299])
        let empty = AnalysisReport(entries: entries, period: day, expense: false)
        XCTAssertTrue(empty.categories.isEmpty)
        XCTAssertTrue(empty.trend.isEmpty)
        XCTAssertEqual(empty.average, 0)
    }

    func testSingleCentAndSelectionAcrossDifferentPeriods() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let day = try XCTUnwrap(ReportPeriod(.day, containing: date))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let entries = [entry("2024-02-29", "餐饮", 1)]
        let points = AnalysisReport(entries: entries, period: month, expense: true).trend
        XCTAssertEqual(TrendPoint.highlighted(in: points, at: nil)?.label, "29日")
        XCTAssertEqual(TrendPoint.highlighted(in: points, at: 27.1)?.amount, 0)
        XCTAssertEqual(TrendPoint.highlighted(in: points, at: 28)?.amount, 1)
        let single = AnalysisReport(entries: entries, period: day, expense: true).trend
        XCTAssertEqual(TrendPoint.highlighted(in: single, at: nil)?.amount, 1)
        XCTAssertNil(TrendPoint.highlighted(in: single, at: 28))
        XCTAssertNil(TrendPoint.highlighted(in: single, at: .nan))
        XCTAssertNil(TrendPoint.highlighted(in: [], at: nil))
        XCTAssertEqual(LedgerDate.key(try XCTUnwrap(month.shifted(1, from: date))), "2024-03-29")
    }

    func testMonthlyRankingUsesSameStableTieBreakAsAnalysis() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-06-02"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let entries = [
            entry("2024-06-02", "餐饮", 100), entry("2024-06-01", "交通", 100),
            entry("2024-06-01", "交通", 200, income: true)
        ]
        let report = AnalysisReport(entries: entries, period: month, expense: true)
        let ledger = LedgerSummary(entries: entries, month: date)
        XCTAssertEqual(report.categories.map(\.id), ["交通", "餐饮"])
        XCTAssertEqual(ledger.categories(expense: true).map(\.id), ["交通", "餐饮"])
        XCTAssertEqual(report.categories.map(\.share), [0.5, 0.5])
        XCTAssertNil(TrendPoint.highlighted(in: report.trend, at: nil))
    }
}
