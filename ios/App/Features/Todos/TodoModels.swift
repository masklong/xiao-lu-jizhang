import Foundation

// 计划只保存默认值。未设置支出表示普通事项，未设置金额则在完成时填写。
struct TodoExpense: Codable, Equatable {
    var bookId: String
    var category: String
    var accountId: String?
    var amount: Int?

    var valid: Bool {
        UUID(uuidString: bookId) != nil && category.validName
            && accountId.map { UUID(uuidString: $0) != nil } != false
            && amount.map { (1...Entry.maxAmount).contains($0) } != false
    }

    func issue(in workspace: LedgerWorkspace) -> String? {
        if !workspace.books.contains(where: { $0.id == bookId && !$0.archived }) {
            return "原账本已归档或删除，请重新选择。"
        }
        if let accountId, !workspace.accounts.contains(where: { $0.id == accountId && !$0.archived }) {
            return "原账户已归档或删除，请重新选择或取消关联。"
        }
        if !workspace.choices("expense").contains(category) || !workspace.children(of: category).isEmpty {
            return "原分类已失效或已细分，请重新选择支出分类。"
        }
        return nil
    }
}

enum TodoUnit: String, Codable, CaseIterable {
    case once, day, week, month, year

    var name: String {
        switch self {
        case .once: "不重复"
        case .day: "天"
        case .week: "周"
        case .month: "个月"
        case .year: "年"
        }
    }

    var component: Calendar.Component {
        switch self {
        case .once, .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }
}

struct TodoSpec: Codable, Equatable {
    var title = ""
    var note = ""
    var start = LedgerDate.key(Date())
    var unit = TodoUnit.once
    var step = 1
    var end: String?
    var minute: Int?
    var advance: Int?
    var expense: TodoExpense?

    var frequency: String {
        if unit == .once { return "不重复" }
        if unit == .month && step == 3 { return "每季度" }
        if unit == .month && step == 6 { return "每半年" }
        if step == 1 { return unit == .month ? "每月" : "每" + unit.name }
        return "每 \(step) " + unit.name
    }

    var reminder: String? {
        guard let minute, let advance else { return nil }
        let day = advance == 0 ? "当天" : "提前 \(advance) 天"
        return day + String(format: " %02d:%02d", minute / 60, minute % 60)
    }

    static func validDay(_ key: String) -> Bool {
        key >= "1900-01-01" && LedgerDate.validDay(key)
    }

    var valid: Bool {
        guard !title.trimmed.isEmpty, title.unicodeScalars.count <= 64, note.unicodeScalars.count <= 500,
              Self.validDay(start), (1...365).contains(step), unit != .once || (step == 1 && end == nil),
              expense?.valid != false, (minute == nil) == (advance == nil) else { return false }
        if let end, !Self.validDay(end) || end < start { return false }
        if let minute, let advance { return (0...1439).contains(minute) && (0...365).contains(advance) }
        return true
    }
}

struct TodoPlan: Codable, Identifiable, Equatable {
    enum State: String, Codable { case active, paused, ended }

    struct Gap: Codable, Equatable {
        let after, before: String
    }

    var id = UUID().uuidString.lowercased()
    var revision = 0
    var spec = TodoSpec()
    var state = State.active
    var cutoff: String?
    var gaps: [Gap] = []

    var valid: Bool {
        guard UUID(uuidString: id) != nil, revision > 0, spec.valid,
              (state == .active) == (cutoff == nil), cutoff.map(TodoSpec.validDay) != false else { return false }
        var previous = ""
        for gap in gaps {
            guard TodoSpec.validDay(gap.after), TodoSpec.validDay(gap.before),
                  previous <= gap.after, gap.after < gap.before else { return false }
            previous = gap.before
        }
        return true
    }

    // 从同一个公历锚点计算，月末和闰日的截短只影响当期。保留全部逾期，按需展开未来期次。
    func pending(today: String, handled: Set<String>, future: Int = 1, includePast: Bool = true) -> [TodoOccurrence] {
        let calendar = Calendar(identifier: .gregorian)
        guard let start = LedgerDate.date(spec.start), let now = LedgerDate.date(today), spec.step > 0 else { return [] }
        let unit = spec.unit.component
        var index = 0
        if !includePast && spec.unit != .once {
            let distance = calendar.dateComponents([unit], from: start, to: now).value(for: unit) ?? 0
            index = max(0, distance / spec.step - 1)
        }
        var result: [TodoOccurrence] = []
        var remaining = future
        let last = min(spec.end ?? "9999-12-31", cutoff ?? "9999-12-31")
        while remaining > 0, let date = calendar.date(byAdding: unit, value: index * spec.step, to: start),
              calendar.component(.year, from: date) <= 9999 {
            let due = LedgerDate.key(date)
            if due > last { break }
            if (includePast || due >= today), !handled.contains(id + "/" + due),
               !gaps.contains(where: { $0.after < due && due < $0.before }) {
                result.append(TodoOccurrence(plan: self, due: due))
                if due > today { remaining -= 1 }
            }
            if spec.unit == .once { break }
            index += 1
        }
        return result
    }
}

struct TodoOccurrence: Identifiable, Equatable {
    let plan: TodoPlan
    let due: String
    var id: String { plan.id + "/" + due }

    static func ordered(_ a: Self, _ b: Self) -> Bool {
        (a.due, a.plan.spec.minute ?? 1440, a.id) < (b.due, b.plan.spec.minute ?? 1440, b.id)
    }

    func fireDate(calendar: Calendar = Calendar(identifier: .gregorian)) -> Date? {
        guard let minute = plan.spec.minute, let advance = plan.spec.advance,
              let date = LedgerDate.date(due),
              let day = calendar.date(byAdding: .day, value: -advance, to: date) else { return nil }
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)
    }
}

struct TodoResult: Codable, Identifiable, Equatable {
    enum Action: String, Codable { case skip, complete, record }

    let planId, due, title, author, request: String
    let action: Action
    let finishedAt: Int
    let entryId: String?
    var id: String { planId + "/" + due }

    var valid: Bool {
        UUID(uuidString: planId) != nil && UUID(uuidString: request) != nil && TodoSpec.validDay(due)
            && author.validName && !title.trimmed.isEmpty && title.unicodeScalars.count <= 64
            && (1...253402300799).contains(finishedAt) && (action == .record) == (entryId != nil)
            && entryId.map { UUID(uuidString: $0) != nil } != false
    }
}

// 撤销后仍可保留原账目。只根据最新快照中的流水决定能否复用。
struct ReopenedTodo: Codable, Identifiable, Equatable {
    let planId, due, request: String
    let entryId: String?
    var id: String { planId + "/" + due }

    var valid: Bool {
        UUID(uuidString: planId) != nil && TodoSpec.validDay(due) && UUID(uuidString: request) != nil
            && entryId.map { UUID(uuidString: $0) != nil } != false
    }
}

struct TodoCollection: Codable, Equatable {
    var plans: [TodoPlan] = []
    var results: [TodoResult] = []
    var reopened: [ReopenedTodo]?
    var handled: Set<String> { Set(results.map(\.id)) }

    var valid: Bool {
        let open = reopened ?? []
        let keys = Set(open.map(\.id))
        let requests = Set(results.map(\.request) + open.map(\.request))
        return open.allSatisfy(\.valid) && keys.count == open.count && keys.isDisjoint(with: handled)
            && requests.count == open.count + results.count
            && plans.allSatisfy(\.valid) && results.allSatisfy(\.valid)
            && Set(plans.map(\.id)).count == plans.count && handled.count == results.count
    }

    func pending(today: String) -> [TodoOccurrence] {
        let done = handled
        return plans.flatMap { $0.pending(today: today, handled: done) }
            .sorted(by: TodoOccurrence.ordered)
    }
}
