import Foundation

// 本地草稿以修订号 0 表示尚未创建，服务端快照只接收正修订号。
protocol WorkspaceResource: Codable, Identifiable, Equatable where ID == String {
    static var path: String { get }
    static var collection: KeyPath<LedgerWorkspace, [Self]> { get }
    var selectionAfterSave: String? { get }
    var revision: Int { get set }
    var snapshotValue: Self { get }
}

extension WorkspaceResource {
    var selectionAfterSave: String? { nil }
    var snapshotValue: Self { self }
}

protocol DatedResource: WorkspaceResource {
    var date: String { get }
}

struct LedgerBook: WorkspaceResource, Hashable {
    static let path = "books"
    static let collection = \LedgerWorkspace.books
    var id: String = UUID().uuidString.lowercased()
    var name: String
    var icon: String
    var archived: Bool = false
    var primary: Bool = false
    var revision: Int = 0

    var selectionAfterSave: String? { revision == 0 ? id : nil }
}

struct LedgerAccount: WorkspaceResource, Hashable {
    var displayName: String { archived ? name + "（已归档）" : name }

    static let path = "accounts"
    static let collection = \LedgerWorkspace.accounts
    static let kinds = ["cash", "bank", "wallet", "investment", "receivable", "credit", "loan", "other"]
    var id: String = UUID().uuidString.lowercased()
    var name: String
    var kind: String
    var opening: Int
    var included: Bool = true
    var archived: Bool = false
    var revision: Int = 0
}

struct LedgerMovement: DatedResource, Hashable {
    static let path = "movements"
    static let collection = \LedgerWorkspace.movements
    var id: String = UUID().uuidString.lowercased()
    var kind: String
    var accountId: String
    var toAccountId: String? = nil
    var amount: Int
    var date: String
    var note: String
    var revision: Int = 0
    // 调账时核对本账户，信用卡和贷款还款时核对转入账户。历史快照不返回此字段。
    var expectedBalance: Int? = nil

    var snapshotValue: Self {
        var value = self
        value.expectedBalance = nil
        return value
    }
}

struct LedgerBudget: WorkspaceResource, Hashable {
    static let path = "budgets"
    static let collection = \LedgerWorkspace.budgets
    var id: String = UUID().uuidString.lowercased()
    var bookId: String
    var period: String
    var category: String
    var amount: Int
    var revision: Int = 0

    var validPeriod: Bool {
        guard period.range(of: #"\A[0-9]{4}(-(0[1-9]|1[0-2]))?\z"#, options: .regularExpression) != nil else {
            return false
        }
        return !period.hasPrefix("0000")
    }
}

// 完整快照和增量合并后共用同一模型。账户跨账本，收支、分析和预算按所选账本过滤。
struct LedgerWorkspace: Codable, Equatable {
    let books: [LedgerBook]
    let accounts: [LedgerAccount]
    let entries: [Entry]
    let budgets: [LedgerBudget]
    let movements: [LedgerMovement]

    func book(preferred id: String?) -> LedgerBook? {
        books.first { $0.id == id && !$0.archived } ?? books.first(where: \.primary)
    }

    private func validIDs<T: WorkspaceResource>(_ values: [T]) -> Bool {
        Set(values.map(\.id)).count == values.count
            && values.allSatisfy { $0.revision > 0 && UUID(uuidString: $0.id) != nil }
    }

    // 流水和资产变动按记账日倒序，每个自然日只需校验一次。
    private func validDays<T: DatedResource>(_ items: [T]) -> Bool {
        var last: String?
        for item in items where item.date != last {
            if let last, item.date > last { return false }
            guard LedgerDate.validDay(item.date) else { return false }
            last = item.date
        }
        return true
    }

    // 父集合改变时只需重查所有引用，已核验的历史金额、日期和修订号继续有效。
    func validateReferences() throws {
        let bookIDs = Set(books.map(\.id))
        let accountIDs = Set(accounts.map(\.id))
        guard entries.allSatisfy({ $0.bookId.map(bookIDs.contains) == true && $0.accountId.map(accountIDs.contains) != false }),
              budgets.allSatisfy({ bookIDs.contains($0.bookId) }),
              movements.allSatisfy({ accountIDs.contains($0.accountId) && $0.toAccountId.map(accountIDs.contains) != false })
        else { throw Failure.invalidResponse }
    }

    func validate() throws {
        try validateReferences()
        guard validIDs(books), validIDs(accounts), validIDs(budgets), validIDs(movements),
              books.filter(\.primary).count == 1,
              books.allSatisfy({ book in
                  book.name.validName && !(book.primary && book.archived)
                      && book.icon.range(of: #"\A[a-zA-Z0-9._-]{1,64}\z"#, options: .regularExpression) != nil
              }),
              accounts.allSatisfy({
                  $0.name.validName && LedgerAccount.kinds.contains($0.kind)
                      && (-Entry.maxAmount...Entry.maxAmount).contains($0.opening)
              }) else { throw Failure.invalidResponse }

        guard validIDs(entries), validDays(entries), validDays(movements),
              entries.allSatisfy({ $0.validFields && $0.author?.validName == true }) else {
            throw Failure.invalidResponse
        }

        var keys = Set<[String]>()
        for budget in budgets {
            guard budget.validPeriod,
                  budget.category.isEmpty || budget.category.validName,
                  (1...Entry.maxAmount).contains(budget.amount),
                  keys.insert([budget.bookId, budget.period, budget.category]).inserted else {
                throw Failure.invalidResponse
            }
        }
        for movement in movements {
            guard movement.expectedBalance == nil,
                  movement.note.unicodeScalars.count <= Entry.maxNoteLength,
                  movement.amount != 0,
                  (-Entry.maxAmount...Entry.maxAmount).contains(movement.amount) else {
                throw Failure.invalidResponse
            }
            switch movement.kind {
            case "transfer":
                guard movement.amount > 0, let target = movement.toAccountId,
                      target != movement.accountId else { throw Failure.invalidResponse }
            case "adjustment":
                guard movement.toAccountId == nil else { throw Failure.invalidResponse }
            default:
                throw Failure.invalidResponse
            }
        }
    }
}
