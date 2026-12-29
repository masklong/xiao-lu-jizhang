import Foundation

struct Failure: LocalizedError {
    let message: String
    var status: Int?
    var interrupted = false

    // 无法判定服务端是否已提交时，只允许查账，不自动重放。
    var uncertainWrite: Bool { status == nil || status == 408 || (status ?? 0) >= 500 }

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

    var expense: Bool { kind == "expense" }

    // 作者由服务端保留，编辑时客户端只提交可写字段。
    var snapshotValue: Self {
        var value = self
        value.author = nil
        return value
    }

    var validFields: Bool {
        (1...Self.maxAmount).contains(amount)
            && ["expense", "income"].contains(kind) && category.validName
            && note.unicodeScalars.count <= Self.maxNoteLength
    }

    var selectionAfterSave: String? { bookId }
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

    // 错误只说明需修正的部分，避免在提示中复述用户粘贴的地址或凭据。
    static func apiBase(_ address: String) throws -> URL {
        let text = address.trimmed
        let schemeError = Failure("请使用以 https:// 开头的服务器地址")
        guard let separator = text.range(of: "://") else { throw schemeError }
        let authority = text[separator.upperBound...].prefix { !"/?#".contains($0) }
        guard !authority.contains("@") else { throw Failure("服务器地址不能包含用户名或密码") }
        // Foundation 对空端口和缺省端口都可能返回 nil。IPv6 方括号内的冒号不分隔端口。
        if let colon = authority.lastIndex(of: ":"), !authority[colon...].contains("]") {
            let port = authority[authority.index(after: colon)...]
            guard port.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(port), (1...65535).contains(number) else {
                throw Failure("端口号应为 1 到 65535 之间的整数")
            }
        }
        guard let url = URL(string: text, encodingInvalidCharacters: false),
              let host = url.host, !host.isEmpty, !host.hasPrefix("."), !host.contains(".."),
              !host.contains(where: { $0.isWhitespace || "@/?#\\".contains($0) }),
              host.rangeOfCharacter(from: .controlCharacters) == nil,
              url.user == nil, url.password == nil else {
            throw Failure("请检查服务器主机名或 IP 地址")
        }
        guard url.query == nil, url.fragment == nil else {
            throw Failure("服务器地址不能包含查询参数或片段")
        }
        var permitted = url.scheme?.lowercased() == "https"
        #if DEBUG && targetEnvironment(simulator)
        // 仅限模拟器联调，真机和发行版本均强制 HTTPS。
        if url.scheme == "http", url.host == "127.0.0.1", url.port != nil {
            permitted = true
        }
        #endif
        guard permitted else { throw schemeError }
        return url.lastPathComponent == "api" ? url : url.appendingPathComponent("api")
    }

    // 分享内容仅使用当前已确认的邀请码，永远不拼接管理恢复码或令牌。
    var invitationText: String? {
        guard owner == true, invitePending != true, valid else { return nil }
        return "一起用小鹿记账\n家庭服务器 \(base.deletingLastPathComponent().absoluteString)\n邀请码 \(code)"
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
