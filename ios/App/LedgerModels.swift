import Foundation

struct Failure: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }

    static let invalidResponse = Failure("服务器返回的数据不完整，请检查地址或刷新重试")
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    func isFamilyCode(length: Int) -> Bool {
        utf8.count == length && utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    // 与服务端按 Unicode 码点计数保持一致，避免组合字符绕过上限。
    var validName: Bool {
        !trimmed.isEmpty && unicodeScalars.count <= 32
    }
}

struct Entry: Codable, Identifiable, Equatable {
    static let maxAmount = 999_999_999_999
    static let maxNoteLength = 500

    let id: String
    let amount: Int
    let kind, category, date, note: String
    let author: String?
    var revision: Int? = nil
    var bookId: String? = nil
    var accountId: String? = nil

    var expense: Bool { kind == "expense" }

    private var validDay: Bool {
        // 账目日期是公历自然日，不随设备时区换日。
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.utf8.count) == [4, 2, 2],
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(parts[0]), year > 0,
              let month = Int(parts[1]), let day = Int(parts[2]) else { return false }
        return DateComponents(timeZone: TimeZone(secondsFromGMT: 0), year: year, month: month, day: day)
            .isValidDate(in: Calendar(identifier: .gregorian))
    }

    var validFields: Bool {
        UUID(uuidString: id) != nil && (1...Self.maxAmount).contains(amount)
            && ["expense", "income"].contains(kind) && category.validName
            && note.unicodeScalars.count <= Self.maxNoteLength && validDay
    }

    var validRecord: Bool {
        validFields && author?.validName == true && (revision ?? 0) >= 1
    }
}

struct Session: Codable, Equatable {
    let base: URL
    let token: String
    var code: String
    // 历史钥匙串中没有身份信息，打开家庭页后再补齐。
    var name: String? = nil
    var owner: Bool? = nil
    var recoveryCode: String? = nil
    // 轮换已发起但尚未拿到新码，旧邀请码不得展示或分享。
    var invitePending: Bool? = nil
    // 选择仅对本设备当前登录生效，同一家人可以使用不同账本。
    var selectedBookID: String? = nil

    static func apiBase(_ address: String) throws -> URL {
        guard let url = URL(string: address.trimmed, encodingInvalidCharacters: false),
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              (1...65535).contains(url.port ?? 443) else {
            throw Failure("请输入完整的 HTTPS 地址")
        }
        var permitted = url.scheme?.lowercased() == "https"
        #if DEBUG && targetEnvironment(simulator)
        // 仅限模拟器联调，真机和发行版本均强制 HTTPS。
        if url.scheme == "http", url.host == "127.0.0.1", url.port != nil {
            permitted = true
        }
        #endif
        guard permitted else { throw Failure("请输入完整的 HTTPS 地址") }
        return url.lastPathComponent == "api" ? url : url.appendingPathComponent("api")
    }

    var valid: Bool {
        guard (try? Self.apiBase(base.absoluteString)) == base,
              token.range(of: #"\A[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil,
              code.isFamilyCode(length: 20),
              invitePending != true || owner == true,
              selectedBookID.map({ UUID(uuidString: $0) != nil }) != false,
              (name == nil && owner == nil) || (name?.validName == true && owner != nil) else { return false }
        guard let recoveryCode else { return true }
        return owner == true && recoveryCode.isFamilyCode(length: 32) && recoveryCode.prefix(8) == code.prefix(8)
    }
}

struct Member: Decodable, Identifiable, Equatable {
    let id, name: String
    let owner, current: Bool
}

struct FamilyInfo: Decodable, Equatable {
    let name: String
    let owner: Bool
    var members: [Member]

    func belongs(to session: Session) -> Bool {
        guard members.allSatisfy({ UUID(uuidString: $0.id) != nil && $0.name.validName }),
              Set(members.map(\.id)).count == members.count,
              members.filter(\.owner).count == 1, members.filter(\.current).count == 1,
              let current = members.first(where: \.current),
              current.name == name, current.owner == owner else { return false }
        return (session.name == nil || session.name == name) && (session.owner == nil || session.owner == owner)
    }
}
