import Foundation

enum LedgerMoney {
    private enum InputIssue: String, Error {
        case empty = ""
        case syntax = "只支持数字和一个小数点"
        case integer = "整数部分最多 10 位"
        case fraction = "小数部分最多 2 位，请核对后再保存"
        case zero = "金额必须大于零"
    }

    // 提示和提交共用同一校验，保留输入中的小数点，不自动舍入。
    private static func parse(_ text: String, allowZero: Bool) -> Result<Int, InputIssue> {
        let value = text.trimmed
        guard !value.isEmpty else { return .failure(.empty) }
        let parts = value.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "," }
        guard parts.count <= 2, !parts[0].isEmpty,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return .failure(.syntax)
        }
        guard parts[0].count <= 10, let whole = Int(parts[0]) else { return .failure(.integer) }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2, let remainder = Int((fraction + "00").prefix(2)) else {
            return .failure(.fraction)
        }
        let amount = whole * 100 + remainder
        guard amount <= Entry.maxAmount else { return .failure(.integer) }
        guard allowZero || amount > 0 else { return .failure(.zero) }
        return .success(amount)
    }

    static func cents(_ text: String, allowZero: Bool = false) -> Int? {
        try? parse(text, allowZero: allowZero).get()
    }

    static func inputError(_ text: String, allowZero: Bool = false) -> String? {
        guard case .failure(let issue) = parse(text, allowZero: allowZero), issue != .empty else { return nil }
        return issue.rawValue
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

    static func validDay(_ date: String) -> Bool {
        // 账目日期是公历自然日，不随设备时区换日。
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.utf8.count) == [4, 2, 2],
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), year > 0,
              let month = Int(parts[1]), let day = Int(parts[2]) else { return false }
        return DateComponents(timeZone: TimeZone(secondsFromGMT: 0), year: year, month: month, day: day)
            .isValidDate(in: Calendar(identifier: .gregorian))
    }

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

enum EntryScope: String, CaseIterable {
    case all = "全部"
    case expense = "支出"
    case income = "收入"

    func includes(_ item: Entry) -> Bool {
        self == .all || item.expense == (self == .expense)
    }
}

struct LedgerDay: Identifiable {
    let id: String
    let entries: [Entry]
    private(set) var spent = Decimal.zero
    private(set) var income = Decimal.zero

    init(id: String, entries: [Entry]) {
        self.id = id
        self.entries = entries
        for item in entries {
            if item.expense { spent += Decimal(item.amount) }
            else { income += Decimal(item.amount) }
        }
    }
}

struct CategoryTotal: Identifiable {
    let id: String
    let amount: Decimal
    let share: Decimal

    let count: Int
    var children: [CategoryTotal] = []

    private struct Bucket {
        var amount = Decimal.zero
        var count = 0

        mutating func add(_ part: EntrySplit, counting: Bool = true) {
            amount += Decimal(part.amount)
            if counting { count += 1 }
        }
    }

    // 先按一级计算全期占比，再按原路径分解组内占比，分母不同，不能相加。
    static func summarize(_ entries: some Sequence<Entry>) -> (total: Decimal, categories: [CategoryTotal]) {
        var groups = [String: Bucket]()
        var details = [String: [String: Bucket]]()
        var total = Decimal.zero
        for item in entries {
            // 同一笔可覆盖同一父级下的多个子项，父级只计一笔。
            var counted = Set<String>()
            for part in item.parts {
                let key = item.expense ? ExpensePath(part.category).root : part.category
                groups[key, default: Bucket()].add(part, counting: counted.insert(key).inserted)
                if item.expense { details[key, default: [:]][part.category, default: Bucket()].add(part) }
            }
            total += Decimal(item.amount)
        }

        func rank(_ amounts: [String: Bucket], outOf sum: Decimal) -> [CategoryTotal] {
            amounts.map { key, value in
                CategoryTotal(id: key, amount: value.amount, share: value.amount / sum, count: value.count)
            }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
        }

        var ranking = rank(groups, outOf: total)
        for index in ranking.indices {
            let group = ranking[index]
            if let parts = details[group.id], parts.count > 1 || parts[group.id] == nil {
                ranking[index].children = rank(parts, outOf: group.amount)
            }
        }
        return (total, ranking)
    }
}

// 金额全程以分计算，同日保持服务端返回的顺序。检索只影响明细，不改变整月统计。
struct LedgerSummary {
    let monthKey: String
    private let sections: [LedgerDay]
    private(set) var entryCount = 0
    private(set) var spent = Decimal.zero
    private(set) var income = Decimal.zero
    var balance: Decimal { income - spent }

    init(entries: [Entry], month: Date) {
        monthKey = LedgerDate.monthKey(month)
        let prefix = monthKey + "-"
        let groups = Dictionary(grouping: entries.lazy.filter { $0.date.hasPrefix(prefix) }, by: \.date)
        sections = groups.map { LedgerDay(id: $0.key, entries: $0.value) }.sorted { $0.id > $1.id }
        for day in sections {
            entryCount += day.entries.count
            spent += day.spent
            income += day.income
        }
    }

    // 数字按元精确匹配，仍允许数字出现在备注里。日小计仅汇总筛选结果。
    func days(matching query: String, scope: EntryScope = .all, accounts: [String: String] = [:]) -> [LedgerDay] {
        let term = query.trimmed
        guard !term.isEmpty || scope != .all else { return sections }
        let match = EntryMatch(term: term, scope: scope, accounts: accounts)
        return sections.compactMap { day in
            let matches = day.entries.filter(match.includes)
            return matches.isEmpty ? nil : LedgerDay(id: day.id, entries: matches)
        }
    }

    func categories(expense: Bool) -> [CategoryTotal] {
        let entries = sections.lazy.flatMap(\.entries).filter { $0.expense == expense }
        return CategoryTotal.summarize(entries).categories
    }
}

// 月内查找和跨月查找沿用同一条件。调用方只传当前账本流水，避免串入其他账本。
struct EntryMatch {
    let term: String
    let scope: EntryScope
    let accounts: [String: String]
    private let cents: Int?

    init(term: String, scope: EntryScope, accounts: [String: String]) {
        self.term = term.trimmed
        self.scope = scope
        self.accounts = accounts
        cents = LedgerMoney.cents(term)
    }

    func includes(_ item: Entry) -> Bool {
        guard scope.includes(item) else { return false }
        return term.isEmpty || item.amount == cents || item.parts.contains { $0.category.localizedCaseInsensitiveContains(term) }
            || item.note.localizedCaseInsensitiveContains(term)
            || item.author?.localizedCaseInsensitiveContains(term) == true
            || item.accountId.flatMap { accounts[$0] }?.localizedCaseInsensitiveContains(term) == true
    }

    func days(in entries: [Entry]) -> [LedgerDay] {
        let groups = Dictionary(grouping: entries.lazy.filter(includes), by: \.date)
        return groups.map { LedgerDay(id: $0.key, entries: $0.value) }.sorted { $0.id > $1.id }
    }
}
