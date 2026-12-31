import Foundation

// 日记只读当前账本的原始收支，同日所有成员合并，拆分分类不增加笔数。
struct LedgerDiary {
    struct Day {
        let key: String
        let future: Bool
        var count = 0
        var expense: Decimal = 0
    }

    enum Shade: Equatable {
        case future, empty, incomeOnly
        case filled(Int)
    }

    enum Metric: String, CaseIterable {
        case count = "收支笔数"
        case expense = "支出总额"

        // 图例与着色共用每档下限。支出以分比较，收入不抵扣支出。
        var bands: [(minimum: Int, label: String)] {
            switch self {
            case .count: return [(1, "1 笔"), (2, "2–3 笔"), (4, "4–6 笔"), (7, "7 笔以上")]
            case .expense: return [(1, "不足 50 元"), (5000, "50 至不足 100 元"),
                                   (10000, "100 至不足 300 元"), (30000, "300 元起")]
            }
        }

        func shade(for day: Day) -> Shade {
            if day.future { return .future }
            if day.count == 0 { return .empty }
            let value = self == .count ? Decimal(day.count) : day.expense
            guard let index = bands.lastIndex(where: { value >= Decimal($0.minimum) }) else {
                return .incomeOnly
            }
            return .filled(index)
        }
    }

    // 每半年从当月 1 日所在周起排，跨半年的一周分两行展示，不重复统计。
    struct Half {
        let leading: Int
        let days: ArraySlice<Day>

        var columns: Int { (leading + days.count + 6) / 7 }

        func index(column: Int, row: Int) -> Int? {
            let index = days.startIndex + column * 7 + row - leading
            guard (0..<7).contains(row), days.indices.contains(index) else { return nil }
            return index
        }
    }

    let days: [Day]
    let halves: [Half]
    let recordedDays: Int

    init(year: ReportPeriod, entries: [Entry], today: String) {
        var totals: [String: Day] = [:]
        for entry in entries where year.contains(entry.date) && entry.date <= today {
            let key = entry.date
            totals[key, default: Day(key: key, future: false)].count += 1
            if entry.expense { totals[key]?.expense += Decimal(entry.amount) }
        }
        recordedDays = totals.count

        let calendar = ReportPeriod.calendar
        let weekday = calendar.component(.weekday, from: year.start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let dates = (0..<year.days).compactMap { offset -> Day? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: year.start) else { return nil }
            let key = LedgerDate.key(date)
            return totals[key] ?? Day(key: key, future: key > today)
        }
        let july = dates.firstIndex { $0.key.hasSuffix("-07-01") } ?? dates.endIndex
        days = dates
        halves = [Half(leading: leading, days: dates[..<july]),
                  Half(leading: (leading + july) % 7, days: dates[july...])]
    }
}
