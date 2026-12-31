import XCTest
@testable import FamilyLedger

final class AnalysisTests: XCTestCase {
    private func entry(_ day: String, _ category: String, _ amount: Int, income: Bool = false) -> Entry {
        Entry(id: UUID().uuidString, amount: amount, kind: income ? "income" : "expense",
              category: category, date: day, note: "", author: "甲", revision: 1)
    }

    func testNewEntryUsesSelectedPeriodAndDailyPointsKeepIdentity() throws {
        let selection = try XCTUnwrap(LedgerDate.date("2024-12-18"))
        let today = try XCTUnwrap(LedgerDate.date("2024-12-29"))
        let day = try XCTUnwrap(ReportPeriod(.day, containing: selection))
        let week = try XCTUnwrap(ReportPeriod(.week, containing: selection))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: selection))
        XCTAssertEqual(day.draftDate(selection: selection, today: today), selection)
        XCTAssertEqual(week.draftDate(selection: selection, today: today), selection)
        XCTAssertEqual(month.draftDate(selection: selection, today: today), today)
        let first = AnalysisReport(entries: [entry("2024-12-18", "餐饮", 300)], period: day, expense: true)
        let second = AnalysisReport(entries: [entry("2024-12-18", "餐饮", 300)], period: day, expense: true)
        XCTAssertNotEqual(first.trend, second.trend)
        XCTAssertNil(ReportDetail.forTrend(first.trend.first, in: second, expense: true))
    }

    func testOpeningDirectionUsesOnlyCurrentPeriodAndPrefersExpensesWhenMixed() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let salary = entry("2024-02-01", "工资", 800, income: true)
        let dinner = entry("2024-02-29", "餐饮", 600)
        let march = entry("2024-03-01", "餐饮", 100)
        XCTAssertTrue(month.prefersExpenses(in: []))
        XCTAssertTrue(month.prefersExpenses(in: [march]))
        XCTAssertFalse(month.prefersExpenses(in: [march, salary]))
        XCTAssertTrue(month.prefersExpenses(in: [salary, dinner]))
    }

    func testTrendTapClearsAutomaticAndManualSelectionButDraggingDoesNot() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let week = try XCTUnwrap(ReportPeriod(.week, containing: date))
        let report = AnalysisReport(entries: [entry("2024-02-29", "交通", 5)], period: week, expense: true)
        let points = report.trend
        var selection = TrendSelection.automatic
        XCTAssertEqual(selection.highlighted(in: points)?.id, 3)
        selection.select(at: 3, in: points, tapping: true)
        XCTAssertNil(selection.highlighted(in: points))
        selection.select(at: 2, in: points, tapping: true)
        XCTAssertEqual(selection.highlighted(in: points)?.amount, 0)
        XCTAssertNil(ReportDetail.forTrend(points[2], in: report, expense: true))
        selection.select(at: 2.1, in: points, tapping: false)
        XCTAssertEqual(selection.highlighted(in: points)?.id, 2)
        selection.select(at: 2, in: points, tapping: true)
        XCTAssertNil(selection.highlighted(in: points))
        selection.select(at: .nan, in: points, tapping: true)
        XCTAssertNil(selection.highlighted(in: points))
    }

    func testDaySelectionSurvivesIndexChangesAndRejectsRemovedEntryOrDifferentBook() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let day = try XCTUnwrap(ReportPeriod(.day, containing: date))
        var first = entry("2024-02-29", "交通", 5)
        first.bookId = UUID().uuidString
        var second = entry("2024-02-29", "交通", 5)
        second.bookId = first.bookId
        let report = AnalysisReport(entries: [second, first], period: day, expense: true)
        var selection = TrendSelection.automatic
        selection.select(at: 1, in: report.trend, tapping: true)
        // 原位置未动而金额已更新时，读数也必须取新快照。
        var revised = report.trend
        revised[1] = TrendPoint(id: 1, label: "2笔", amount: 1234, entryID: second.id)
        XCTAssertEqual(selection.highlighted(in: revised)?.amount, 1234)
        let updated = AnalysisReport(entries: [second], period: day, expense: true)
        XCTAssertEqual(selection.highlighted(in: updated.trend)?.title(for: .day), "第1笔")
        XCTAssertNil(selection.highlighted(in: AnalysisReport(entries: [first], period: day, expense: true).trend))
        let detail = try XCTUnwrap(ReportDetail.forTrend(report.trend[1], in: report, expense: true))
        XCTAssertEqual(detail.records(in: [second, first]), [second])
        second.bookId = UUID().uuidString
        XCTAssertTrue(detail.records(in: [second, first]).isEmpty)
        let all = try XCTUnwrap(ReportDetail.forTrend(nil, in: report, expense: true))
        XCTAssertEqual(all.records(in: [second, first]), [first])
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

    func testWeeklyListRetainsZeroDaysAndClearsRemovedDetail() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-28"))
        let week = try XCTUnwrap(ReportPeriod(.week, containing: date))
        let food = entry("2024-02-28", "餐饮", 600)
        let pay = entry("2024-02-27", "工资", 12300, income: true)
        let report = AnalysisReport(entries: [food, pay], period: week, expense: true)
        let points = report.trend
        XCTAssertEqual(points.map { $0.title(for: .week) }, ["周一", "周二", "周三", "周四", "周五", "周六", "周日"])
        XCTAssertEqual(points.map(\.amount), [0, 0, 600, 0, 0, 0, 0])
        let detail = try XCTUnwrap(ReportDetail.forTrend(points[2], in: report, expense: true))
        XCTAssertEqual(detail.records(in: [food, pay]), [food])
        XCTAssertTrue(detail.records(in: [pay]).isEmpty)
        let income = AnalysisReport(entries: [food, pay], period: week, expense: false)
        XCTAssertEqual(income.trend[1].amount, 12300)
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

    func testDetailFilterPreservesSameDayOrderAndCategory() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let month = try XCTUnwrap(ReportPeriod(.month, containing: date))
        let entries = [
            entry("2024-03-01", "交通", 1), entry("2024-02-29", "交通", 4),
            entry("2024-02-29", "餐饮", 2), entry("2024-02-29", "交通", 3),
            entry("2024-02-28", "交通", 5, income: true), entry("2024-02-01", "交通", 6)
        ]
        XCTAssertEqual(month.filter(entries, expense: true, category: "交通").map(\.amount), [4, 3, 6])
        XCTAssertEqual(month.filter(entries, expense: true).map(\.amount), [4, 2, 3, 6])
    }

    func testTrendOpensMatchingRecordsAcrossPeriods() throws {
        let date = try XCTUnwrap(LedgerDate.date("2024-02-29"))
        let entries = [
            entry("2024-03-01", "交通", 5), entry("2024-02-29", "交通", 4), entry("2024-02-29", "餐饮", 3),
            entry("2024-02-29", "工资", 500, income: true), entry("2024-02-01", "交通", 2)
        ]

        func amounts(_ unit: ReportPeriod.Unit, _ index: Int, expense: Bool = true) throws -> [Int] {
            let period = try XCTUnwrap(ReportPeriod(unit, containing: date))
            let report = AnalysisReport(entries: entries, period: period, expense: expense)
            let detail = try XCTUnwrap(ReportDetail.forTrend(report.trend[index], in: report, expense: expense))
            return detail.records(in: entries).map(\.amount)
        }

        XCTAssertEqual(try amounts(.year, 1), [4, 3, 2])
        XCTAssertEqual(try amounts(.month, 28), [4, 3])
        XCTAssertEqual(try amounts(.week, 3), [4, 3])
        XCTAssertEqual(try amounts(.day, 0), [3])
        XCTAssertEqual(try amounts(.day, 1), [4])
        XCTAssertEqual(try amounts(.day, 0, expense: false), [500])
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

    func testCategorySharesKeepVerySmallSpendingVisible() {
        let entries = [entry("2024-06-02", "交通", 1), entry("2024-06-01", "餐饮", 9999)]
        let summary = CategoryTotal.summarize(entries)
        XCTAssertEqual(summary.categories.map(\.shareText), [">99.9%", "<0.1%"])
    }

    func testExpenseGroupsIncludeDirectHistoryAndKeepChildrenDistinct() throws {
        let day = "2024-02-29"
        let period = try XCTUnwrap(ReportPeriod(.month, containing: XCTUnwrap(LedgerDate.date(day))))
        let old = entry(day, "餐饮", 200)
        let meal = entry(day, "餐饮 / 其他", 600)
        let records = [old, meal, entry(day, "购物 / 其他", 200), entry(day, "其他", 900, income: true)]
        let report = AnalysisReport(entries: records, period: period, expense: true)
        XCTAssertEqual(report.total, 1000)
        XCTAssertEqual(report.trend.reduce(Decimal.zero) { $0 + $1.amount }, 1000)
        let food = try XCTUnwrap(report.categories.first)
        XCTAssertEqual(food.id, "餐饮")
        XCTAssertEqual(food.count, 2)
        XCTAssertEqual(food.share, Decimal(8) / 10)
        XCTAssertEqual(food.children.map(\.amount), [600, 200])
        XCTAssertEqual(food.children.first?.share, Decimal(3) / 4)
        XCTAssertEqual(period.filter(records, expense: true, category: "餐饮"), [old, meal])
        XCTAssertEqual(period.filter(records, expense: true, category: "餐饮", exact: true), [old])
        XCTAssertEqual(period.filter(records, expense: true, category: meal.category), [meal])
    }
}
