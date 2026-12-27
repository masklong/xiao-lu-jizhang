import Foundation

// 本地草稿以修订号 0 表示尚未创建，服务端快照只接收正修订号。
protocol WorkspaceResource: Codable, Identifiable, Equatable where ID == String {
    static var path: String { get }
    var revision: Int { get set }
    var snapshotValue: Self { get }
}

extension WorkspaceResource {
    var snapshotValue: Self { self }
}

struct LedgerBook: WorkspaceResource, Hashable {
    static let path = "books"
    var id: String = UUID().uuidString.lowercased()
    var name: String
    var icon: String
    var archived: Bool = false
    var primary: Bool = false
    var revision: Int = 0
}

struct LedgerAccount: WorkspaceResource, Hashable {
    static let path = "accounts"
    static let kinds = ["cash", "bank", "wallet", "investment", "receivable", "credit", "loan", "other"]
    var id: String = UUID().uuidString.lowercased()
    var name: String
    var kind: String
    var opening: Int
    var included: Bool = true
    var archived: Bool = false
    var revision: Int = 0
}

struct LedgerMovement: WorkspaceResource, Hashable {
    static let path = "movements"
    var id: String = UUID().uuidString.lowercased()
    var kind: String
    var accountId: String
    var toAccountId: String? = nil
    var amount: Int
    var date: String
    var note: String
    var revision: Int = 0
    // 仅用于校准时的并发核对，不写入服务器返回的历史记录。
    var expectedBalance: Int? = nil

    var snapshotValue: Self {
        var value = self
        value.expectedBalance = nil
        return value
    }
}

struct LedgerBudget: WorkspaceResource, Hashable {
    static let path = "budgets"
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

// 一次响应对应同一事务的家庭全量数据。账户跨账本，收支、分析和预算按所选账本过滤。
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

    // 先核验引用与金额，再一次性替换界面数据，避免孤立记录让余额或预算少算。
    func validate() throws {
        let bookIDs = Set(books.map(\.id))
        let accountIDs = Set(accounts.map(\.id))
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

        guard Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ item in
                  item.validRecord && item.bookId.map(bookIDs.contains) == true
                      && item.accountId.map(accountIDs.contains) != false
              }) else { throw Failure.invalidResponse }

        var keys = Set<[String]>()
        for budget in budgets {
            guard bookIDs.contains(budget.bookId), budget.validPeriod,
                  budget.category.isEmpty || budget.category.validName,
                  (1...Entry.maxAmount).contains(budget.amount),
                  keys.insert([budget.bookId, budget.period, budget.category]).inserted else {
                throw Failure.invalidResponse
            }
        }
        for movement in movements {
            guard accountIDs.contains(movement.accountId), movement.expectedBalance == nil,
                  movement.note.unicodeScalars.count <= Entry.maxNoteLength,
                  LedgerDate.date(movement.date) != nil, movement.amount != 0,
                  (-Entry.maxAmount...Entry.maxAmount).contains(movement.amount) else {
                throw Failure.invalidResponse
            }
            switch movement.kind {
            case "transfer":
                guard movement.amount > 0, let target = movement.toAccountId,
                      target != movement.accountId, accountIDs.contains(target) else { throw Failure.invalidResponse }
            case "adjustment":
                guard movement.toAccountId == nil else { throw Failure.invalidResponse }
            default:
                throw Failure.invalidResponse
            }
        }
    }
}
