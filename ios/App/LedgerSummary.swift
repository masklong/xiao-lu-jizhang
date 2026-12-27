import Foundation

enum LedgerMoney {
    // 接受数字键盘的两种小数点，原样校验后按分提交，不做隐式舍入。
    static func cents(_ text: String) -> Int? {
        let value = text.trimmed.replacingOccurrences(of: ",", with: ".")
        guard value.range(of: #"^[0-9]{1,10}(\.[0-9]{0,2})?$"#, options: .regularExpression) != nil else {
            return nil
        }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = parts.first.flatMap({ Int($0) }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard let remainder = Int((fraction + "00").prefix(2)) else { return nil }
        let amount = whole * 100 + remainder
        return (1...Entry.maxAmount).contains(amount) ? amount : nil
    }

    static func input(_ cents: Int) -> String {
        String(format: "%lld.%02lld", Int64(cents / 100), Int64(cents % 100))
    }

    static func display(_ cents: Decimal) -> String {
        (cents / 100).formatted(.currency(code: "CNY").locale(Locale(identifier: "zh_CN")))
    }
}

enum LedgerDate {
    // 账本的记账日按公历自然日保存，不经 UTC 时间戳转换。
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func key(_ date: Date) -> String {
        formatter.string(from: date)
    }

    static func date(_ value: String) -> Date? {
        // 部分系统会把平年 2 月 29 日进位为 3 月 1 日，回写比较可拒绝这种隐式修正。
        guard let date = formatter.date(from: value), key(date) == value else { return nil }
        return date
    }

    static func monthKey(_ date: Date) -> String {
        String(key(date).prefix(7))
    }

    static func shift(_ date: Date, months: Int) -> Date? {
        let calendar = Calendar(identifier: .gregorian)
        guard let next = calendar.date(byAdding: .month, value: months, to: date),
              calendar.component(.era, from: next) == 1,
              calendar.component(.year, from: next) <= 9999 else { return nil }
        return next
    }

    static func monthTitle(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        return "\(calendar.component(.year, from: date)) 年 \(calendar.component(.month, from: date)) 月"
    }

    static func dayTitle(_ key: String) -> String {
        guard let date = date(key) else { return key }
        let calendar = Calendar(identifier: .gregorian)
        let title = "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日"
        if calendar.isDateInToday(date) { return "今天  ·  " + title }
        if calendar.isDateInYesterday(date) { return "昨天  ·  " + title }
        return title + "  ·  周" + ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
    }
}

struct LedgerDay: Identifiable {
    let id: String
    let entries: [Entry]
}

struct CategoryTotal: Identifiable {
    let id: String
    let amount: Decimal
    let share: Decimal

    // 先按周期与收支类型筛选，再由同一批流水计算总额和占比，同额按分类名稳定排序。
    static func summarize(_ entries: some Sequence<Entry>) -> (total: Decimal, categories: [CategoryTotal]) {
        let amounts = entries.reduce(into: [String: Decimal]()) { result, item in
            result[item.category, default: 0] += Decimal(item.amount)
        }
        let total = amounts.values.reduce(Decimal.zero, +)
        guard total > 0 else { return (0, []) }
        var ranking: [CategoryTotal] = amounts.map { key, value in
            CategoryTotal(id: key, amount: value, share: value / total)
        }
        ranking.sort { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
        return (total, ranking)
    }
}

// 金额全程以分计算，同日保持服务端返回的顺序。检索只影响明细，不改变整月统计。
struct LedgerSummary {
    let entries: [Entry]
    let spent: Decimal
    let income: Decimal
    var balance: Decimal { income - spent }

    init(entries: [Entry], month: Date) {
        let prefix = LedgerDate.monthKey(month) + "-"
        self.entries = entries.filter { $0.date.hasPrefix(prefix) }
        spent = self.entries.reduce(Decimal.zero) { $0 + ($1.expense ? Decimal($1.amount) : 0) }
        income = self.entries.reduce(Decimal.zero) { $0 + ($1.expense ? 0 : Decimal($1.amount)) }
    }

    func days(matching query: String) -> [LedgerDay] {
        let term = query.trimmed
        let visible = entries.filter { item in
            term.isEmpty || item.category.localizedCaseInsensitiveContains(term) ||
                item.note.localizedCaseInsensitiveContains(term) ||
                (item.author ?? "").localizedCaseInsensitiveContains(term)
        }
        let groups = Dictionary(grouping: visible, by: \.date)
        return groups.map { LedgerDay(id: $0.key, entries: $0.value) }.sorted { $0.id > $1.id }
    }

    func categories(expense: Bool) -> [CategoryTotal] {
        CategoryTotal.summarize(entries.lazy.filter { $0.expense == expense }).categories
    }
}
