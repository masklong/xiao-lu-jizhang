import Foundation

extension CategoryTotal {
    // 四舍五入后也要区分「几乎全部」和「全部」，环图和排行共用一个精度。
    var shareText: String {
        if share > 0, share < 0.001 { return "<0.1%" }
        if share > 0.999, share < 1 { return ">99.9%" }
        return share.formatted(.percent.precision(.fractionLength(0...1)))
    }
}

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

        var currentTitle: String {
            switch self {
            case .day: return "今天"
            case .week: return "本周"
            case .month: return "本月"
            case .year: return "今年"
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

    static var calendar: Calendar {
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
    let key: String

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
        switch unit {
        case .year: key = String(firstKey.prefix(4))
        case .month: key = String(firstKey.prefix(7))
        case .day, .week: key = firstKey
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

    func contains(_ date: String) -> Bool {
        firstKey <= date && date <= lastKey
    }

    // 首次打开只有收入的周期时直接展示收入，主动选择过方向后保持用户的比较口径。
    func prefersExpenses(in entries: [Entry]) -> Bool {
        var hasIncome = false
        for entry in entries where contains(entry.date) {
            if entry.expense { return true }
            hasIncome = true
        }
        return !hasIncome
    }

    // 从空图补记时尊重选中的日期，只有今天属于当前周期时才优先今天。
    func draftDate(selection: Date, today: Date = Date()) -> Date {
        (start..<end).contains(today) ? today : selection
    }

    // 过滤保留快照的日期倒序和同日新增顺序，日趋势单独反向展示。
    func filter(_ entries: [Entry], expense: Bool, category: String? = nil, exact: Bool = false) -> [Entry] {
        entries.filter { item in
            guard item.expense == expense, contains(item.date) else { return false }
            guard let category else { return true }
            return item.share(in: category, exact: exact) > 0
        }
    }
}

struct TrendPoint: Identifiable, Equatable {
    let id: Int
    let label: String
    let amount: Decimal

    // 周图轴标签只有单字，替代清单和高亮说明需明确读成星期几。
    func title(for unit: ReportPeriod.Unit) -> String {
        switch unit {
        case .day: return "第\(id + 1)笔"
        case .week: return "周" + label
        case .month, .year: return label
        }
    }

    // 日图中同额流水也必须有不同身份，替换流水后旧选点随之清空。
    var entryID: String?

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

// 自动标注唯一有记录的点。用户收起后保留整期视图，避免立即重新选中。
enum TrendSelection: Equatable {
    case automatic
    case selected(TrendPoint)
    case cleared

    func highlighted(in points: [TrendPoint]) -> TrendPoint? {
        switch self {
        case .automatic: return TrendPoint.highlighted(in: points, at: nil)
        case .cleared: return nil
        case .selected(let point):
            // 日图新增或移除流水后顺序可能改变，按流水身份跟随，其他周期按日期位置。
            if let id = point.entryID {
                // 拖动时直接读取原位置；同步导致顺序变化才按身份回查。
                if points.indices.contains(point.id), points[point.id].entryID == id { return points[point.id] }
                return points.first { $0.entryID == id }
            }
            guard points.indices.contains(point.id) else { return nil }
            return points[point.id]
        }
    }

    mutating func select(at position: Double, in points: [TrendPoint], tapping: Bool) {
        guard let point = TrendPoint.highlighted(in: points, at: position) else { return }
        self = tapping && point == highlighted(in: points) ? .cleared : .selected(point)
    }
}

struct AnalysisReport {
    let period: ReportPeriod
    let entries: [Entry]
    let total: Decimal
    let categories: [CategoryTotal]

    var average: Decimal { total / Decimal(period.days) }

    init(entries: [Entry], period: ReportPeriod, expense: Bool) {
        self.period = period
        self.entries = period.filter(entries, expense: expense)
        let summary = CategoryTotal.summarize(self.entries)
        total = summary.total
        categories = summary.categories
    }

    // 流水不记录时分。日视图按新增先后逐笔展示，周、月按天，年按月，空桶保持零。
    var trend: [TrendPoint] {
        if period.unit == .day {
            return entries.reversed().enumerated().map { index, entry in
                TrendPoint(id: index, label: "\(index + 1)笔", amount: Decimal(entry.amount), entryID: entry.id)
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
