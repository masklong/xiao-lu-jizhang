import Foundation

// 一笔支出只关联一个账户，各分类份额按分保存。
struct EntrySplit: Codable, Equatable, Identifiable {
    static let limit = 32
    let category: String
    let amount: Int
    var id: String { category }

    static func valid(_ parts: [Self], total: Int) -> Bool {
        (2...limit).contains(parts.count) && Set(parts.map(\.category)).count == parts.count
            && parts.allSatisfy { $0.category.validName && $0.category == $0.category.trimmed && (1...Entry.maxAmount).contains($0.amount) }
            && parts.reduce(0) { $0 + $1.amount } == total
    }
}

struct Entry: DatedResource {
    static let path = "entries"
    static let collection = \LedgerWorkspace.entries
    static let maxAmount = 999_999_999_999
    static let maxNoteLength = 500

    let id: String
    let amount: Int
    let kind, category, date, note: String
    var author: String?
    var revision: Int = 0
    var bookId: String? = nil
    var accountId: String? = nil

    // 家庭成员标识只用于区分同名记账人，旧服务和已匿名化的数据没有该值。
    var memberId: String?
    var splits: [EntrySplit]?
    // 服务端隐藏资产关联时，这笔流水只能看，不能覆盖原账户。
    var locked: Bool?

    var parts: [EntrySplit] { splits ?? [EntrySplit(category: category, amount: amount)] }
    var categoryTitle: String { splits.map { category + " 等\($0.count)类" } ?? category }

    // 明细展示匹配的份额，点击编辑仍传原始流水。
    func share(in path: String?, exact: Bool) -> Int {
        guard let path else { return amount }
        return parts.reduce(0) { sum, part in
            let included = ExpensePath.matches(part.category, category: path, expense: expense, exact: exact)
            return included ? sum + part.amount : sum
        }
    }

    var expense: Bool { kind == "expense" }

    // 作者由服务端保留，编辑时客户端只提交可写字段。
    var snapshotValue: Self {
        var value = self
        value.author = nil
        value.memberId = nil
        return value
    }

    var validFields: Bool {
        if let memberId, UUID(uuidString: memberId) == nil { return false }
        if let splits {
            guard expense, splits.first?.category == category, EntrySplit.valid(splits, total: amount) else { return false }
        }
        return (1...Self.maxAmount).contains(amount)
            && ["expense", "income"].contains(kind) && category.validName
            && note.unicodeScalars.count <= Self.maxNoteLength
    }

    var selectionAfterSave: String? { bookId }
}
