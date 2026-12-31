import XCTest
@testable import FamilyLedger

final class LedgerDiaryTests: XCTestCase {
    private func diary(_ entries: [Entry], today: String = "2025-01-01", year: String = "2024") throws -> LedgerDiary {
        let date = try XCTUnwrap(LedgerDate.date(year + "-03-01"))
        let period = try XCTUnwrap(ReportPeriod(.year, containing: date))
        return LedgerDiary(year: period, entries: entries, today: today)
    }

    private func entry(_ date: String, amount: Int, income: Bool = false) -> Entry {
        Entry(id: UUID().uuidString, amount: amount, kind: income ? "income" : "expense",
              category: income ? "工资" : "餐饮", date: date, note: "", author: income ? "乙" : "甲")
    }

    func testMembersAndSplitsCountOriginalEntriesOnce() throws {
        var split = entry("2024-02-29", amount: 2500)
        split.splits = [EntrySplit(category: "餐饮", amount: 1000), EntrySplit(category: "交通", amount: 1500)]
        let entries = [entry("2023-12-31", amount: 1500), split, entry("2024-02-29", amount: 2500),
                       entry("2024-02-29", amount: 99999, income: true), entry("2024-03-01", amount: 10, income: true),
                       entry("2025-01-01", amount: 10)]
        let report = try diary(entries)
        XCTAssertEqual(report.recordedDays, 2)
        let february = report.days[59]
        XCTAssertEqual(february.key, "2024-02-29")
        XCTAssertEqual(february.count, 3)
        XCTAssertEqual(february.expense, 5000)
        XCTAssertEqual(LedgerDiary.Metric.count.shade(for: february), .filled(1))
        XCTAssertEqual(LedgerDiary.Metric.expense.shade(for: february), .filled(1))
        XCTAssertEqual(LedgerDiary.Metric.expense.shade(for: report.days[60]), .incomeOnly)
        XCTAssertEqual(LedgerDiary.Metric.count.shade(for: report.days[60]), .filled(0))
    }

    func testFutureEntriesAppearOnlyOnTheirDayAndFollowCorrections() throws {
        let item = entry("2024-01-02", amount: 100)
        let before = try diary([item], today: "2024-01-01")
        XCTAssertEqual(before.recordedDays, 0)
        for mode in LedgerDiary.Metric.allCases {
            XCTAssertEqual(mode.shade(for: before.days[0]), .empty)
            XCTAssertEqual(mode.shade(for: before.days[1]), .future)
        }
        XCTAssertEqual(before.days[1].count, 0)
        XCTAssertEqual(before.days[1].expense, 0)
        XCTAssertEqual(try diary([item], today: "2024-01-02").recordedDays, 1)
        let moved = Entry(id: item.id, amount: item.amount, kind: item.kind, category: item.category,
                          date: "2024-01-01", note: "", revision: item.revision + 1)
        let corrected = try diary([moved])
        XCTAssertEqual(corrected.days[0].count, 1)
        XCTAssertEqual(corrected.days[1].count, 0)
        XCTAssertEqual(try diary([]).recordedDays, 0)
    }

    func testMetricBoundariesInCents() {
        for (amount, index) in [(1, 0), (4999, 0), (5000, 1), (9999, 1), (10000, 2), (29999, 2), (30000, 3), (Entry.maxAmount, 3)] {
            let day = LedgerDiary.Day(key: "2024-12-31", future: false, count: 1, expense: Decimal(amount))
            XCTAssertEqual(LedgerDiary.Metric.expense.shade(for: day), .filled(index))
        }
        for (count, index) in [(1, 0), (2, 1), (3, 1), (4, 2), (6, 2), (7, 3), (99, 3)] {
            let day = LedgerDiary.Day(key: "2024-12-31", future: false, count: count)
            XCTAssertEqual(LedgerDiary.Metric.count.shade(for: day), .filled(index))
        }
    }

    func testGridStartsOnMondayAndIncludesEachDateOnce() throws {
        for (year, count, leading, july) in [("2023", 365, 6, 5), ("2024", 366, 0, 0), ("2029", 365, 0, 6)] {
            let report = try diary([], year: year)
            XCTAssertEqual(report.days.count, count)
            XCTAssertEqual(report.halves.map(\.leading), [leading, july])
            XCTAssertEqual(report.halves[0].days.last?.key, year + "-06-30")
            XCTAssertEqual(report.halves[1].days.first?.key, year + "-07-01")
            var indices: [Int] = []
            for half in report.halves {
                for column in 0..<half.columns {
                    indices += (0..<7).compactMap { half.index(column: column, row: $0) }
                }
            }
            XCTAssertEqual(indices, Array(0..<count))
            XCTAssertEqual(report.days.last?.key, year + "-12-31")
        }
    }
}
