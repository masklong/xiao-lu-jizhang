import Foundation

// 分析和预算共用自然日边界，按公历周一到周日分周，不按秒数推算跨月天数。
struct ReportPeriod {
    enum Unit: String, CaseIterable {
        case day, week, month, year

        var title: String {
            switch self {
            case .day: return "日"
            case .week: return "周"
            case .month: return "月"
            case .year: return "年"
            }
        }

        var component: Calendar.Component {
            switch self {
            case .day: return .day
            case .week: return .weekOfYear
            case .month: return .month
            case .year: return .year
            }
        }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }

    let unit: Unit
    let start: Date
    let end: Date
    let days: Int
    let firstKey: String
    let lastKey: String

    init?(_ unit: Unit, containing date: Date) {
        let calendar = Self.calendar
        guard let interval = calendar.dateInterval(of: unit.component, for: date),
              let last = calendar.date(byAdding: .day, value: -1, to: interval.end),
              let count = calendar.dateComponents([.day], from: interval.start, to: interval.end).day,
              count > 0, calendar.component(.era, from: interval.start) == 1,
              calendar.component(.year, from: last) <= 9999 else { return nil }
        self.unit = unit
        start = interval.start
        end = interval.end
        days = count
        firstKey = LedgerDate.key(interval.start)
        lastKey = LedgerDate.key(last)
    }

    var key: String {
        switch unit {
        case .year: return String(firstKey.prefix(4))
        case .month: return String(firstKey.prefix(7))
        case .day, .week: return firstKey
        }
    }

    var title: String {
        switch unit {
        case .day: return firstKey
        case .week:
            if firstKey.prefix(4) == lastKey.prefix(4) {
                return "\(firstKey) 至 \(lastKey.suffix(5))"
            }
            return "\(firstKey) 至 \(lastKey)"
        case .month: return LedgerDate.monthTitle(start)
        case .year: return "\(key) 年"
        }
    }

    func shifted(_ step: Int, from selection: Date? = nil) -> Date? {
        guard let date = Self.calendar.date(byAdding: unit.component, value: step, to: selection ?? start),
              ReportPeriod(unit, containing: date) != nil else { return nil }
        return date
    }

    func remainingDays(on date: Date) -> Int {
        if date < start { return days }
        if date >= end { return 0 }
        let calendar = Self.calendar
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: end).day ?? 0
    }

    func filter(_ entries: [Entry], expense: Bool) -> [Entry] {
        entries.filter { $0.expense == expense && $0.date >= firstKey && $0.date <= lastKey }
    }
}

struct TrendPoint: Identifiable, Equatable {
    let id: Int
    let label: String
    let amount: Decimal

    var yuan: Double { NSDecimalNumber(decimal: amount / 100).doubleValue }

    // 只出现一次消费时直接标出金额。手势落在没有流水的日期时仍显示该日的零值。
    static func highlighted(in points: [TrendPoint], at position: Double?) -> TrendPoint? {
        if let position {
            guard let index = Int(exactly: position.rounded()), points.indices.contains(index) else { return nil }
            return points[index]
        }
        let active = points.lazy.filter { $0.amount > 0 }.prefix(2)
        return active.count == 1 ? active.first : nil
    }
}

struct AnalysisReport {
    let period: ReportPeriod
    let expense: Bool
    let entries: [Entry]
    let total: Decimal
    let categories: [CategoryTotal]

    var average: Decimal { total / Decimal(period.days) }

    init(entries: [Entry], period: ReportPeriod, expense: Bool) {
        self.period = period
        self.expense = expense
        self.entries = period.filter(entries, expense: expense)
        let summary = CategoryTotal.summarize(self.entries)
        total = summary.total
        categories = summary.categories
    }

    // 流水不记录时分。日视图按新增先后逐笔展示，周、月按天，年按月，空桶保持零。
    var trend: [TrendPoint] {
        if period.unit == .day {
            return entries.reversed().enumerated().map { index, entry in
                TrendPoint(id: index, label: "\(index + 1)笔", amount: Decimal(entry.amount))
            }
        }
        let yearly = period.unit == .year
        let count = yearly ? 12 : period.days
        let amounts = entries.reduce(into: [String: Decimal]()) { result, item in
            let key = yearly ? String(item.date.prefix(7)) : item.date
            result[key, default: 0] += Decimal(item.amount)
        }
        let calendar = Calendar(identifier: .gregorian)
        return (0..<count).compactMap { index in
            guard let date = calendar.date(byAdding: yearly ? .month : .day, value: index, to: period.start) else {
                return nil
            }
            let key = yearly ? LedgerDate.monthKey(date) : LedgerDate.key(date)
            let label: String
            switch period.unit {
            case .week: label = ["一", "二", "三", "四", "五", "六", "日"][index]
            case .year: label = "\(index + 1)月"
            default: label = "\(index + 1)日"
            }
            return TrendPoint(id: index, label: label, amount: amounts[key] ?? 0)
        }
    }
}
