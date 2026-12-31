import Foundation

// 关联家庭只保存成员定位信息和本机收到的管理码，登录令牌始终属于个人账号。
struct FamilyLink: Codable, Equatable, Identifiable {
    let id, name, family: String
    var owner: Bool
    var title: String?
    var admin: Bool?
    var avatar: String?
    var permissions: Set<Capability>?

    var valid: Bool {
        UUID(uuidString: id) != nil && name.validName && family.isFamilyCode(length: 8)
            && title?.validName != false
    }
}

struct FamilyKeys: Codable, Equatable {
    let code: String
    let recoveryCode: String?
    let pending: Bool?
    let selectedBookID: String?
    var inviteVersion: UUID?
    var recoveryVersion: UUID?
}

struct Session: Codable, Equatable {
    let base: URL
    let token: String
    var code: String
    // 历史钥匙串中没有身份信息，打开家庭页后再补齐。
    var name: String? = nil
    var owner: Bool? = nil
    var recoveryCode: String? = nil
    var personal: Bool? = nil
    var link: FamilyLink?
    var personalName: String?
    var personalBook: String?
    var savedKeys: [String: FamilyKeys]?
    // 轮换已发起但尚未拿到新码，旧邀请码不得展示或分享。
    var invitePending: Bool? = nil
    // 选择仅对本设备当前登录生效，同一家人可以使用不同账本。
    var selectedBookID: String? = nil
    var inviteVersion: UUID?
    var recoveryVersion: UUID?

    // 旧钥匙串首次核对后记住服务具备逐项授权，禁止后续响应静默降级。
    var requiresAccess: Bool?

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
        guard personal != true, owner == true, invitePending != true, !code.isEmpty, valid else { return nil }
        return "一起用小鹿记账\n家庭服务器 \(base.deletingLastPathComponent().absoluteString)\n邀请码 \(code)"
    }

    var valid: Bool {
        if let link {
            guard link.valid, link.owner == owner, link.name == name, personal != true,
                  personalName?.validName == true, code.isEmpty || code.hasPrefix(link.family),
                  personalBook.map({ UUID(uuidString: $0) != nil }) != false else { return false }
        }
        guard (try? Self.apiBase(base.absoluteString)) == base,
              token.range(of: #"\A[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil,
              personal == true ? code.isEmpty : (code.isFamilyCode(length: 20) || (link != nil && code.isEmpty)),
              invitePending != true || owner == true,
              selectedBookID.map({ UUID(uuidString: $0) != nil }) != false,
              (name == nil && owner == nil) || (name?.validName == true && owner != nil) else { return false }
        if personal == true { return owner == true && recoveryCode == nil && invitePending != true }
        guard let recoveryCode else { return true }
        return owner == true && recoveryCode.isFamilyCode(length: 32) && recoveryCode.hasPrefix(link?.family ?? String(code.prefix(8)))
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
    var links: [FamilyLink]?
    var access: SpaceAccess?
    var profile: FamilyProfile?
    var authorizations: [String: AuthorizationInfo]?

    func belongs(to session: Session) -> Bool {
        if session.requiresAccess == true, access == nil { return false }
        if let links {
            guard session.personal == true, Set(links.map(\.id)).count == links.count,
                  links.allSatisfy({ $0.valid && $0.title != nil }) else { return false }
        }
        guard members.allSatisfy({ UUID(uuidString: $0.id) != nil && $0.name.validName }),
              Set(members.map(\.id)).count == members.count,
              members.filter(\.owner).count == 1, members.filter(\.current).count == 1,
              let current = members.first(where: \.current),
              current.name == name, current.owner == owner, session.link.map({ $0.id == current.id }) != false else { return false }
        if let access {
            guard access.valid, access.id == current.id, (access.role == .owner) == owner,
                  (access.accountId != nil) == (session.personal == true) else { return false }
            if session.personal == true { return profile == nil && links != nil && session.name == name }
            guard let profile, profile.title.validName, FamilyProfile.avatars.contains(profile.avatar),
                  profile.successor.map({ id in members.contains { $0.id == id && !$0.owner } }) != false,
                  !profile.invitation.contains(.members) else { return false }
            if let authorizations {
                guard Set(authorizations.keys) == Set(members.map(\.id)),
                      authorizations.values.allSatisfy({ grant in
                          grant.permissions.allSatisfy { $0.dependencies.isSubset(of: grant.permissions) }
                      }) else { return false }
            }
            // 转移管理权会改变 owner。受保护接口返回的同一成员身份才可更新旧角色。
            return session.name == nil || session.name == name
        }
        return profile == nil && authorizations == nil && (session.name == nil || session.name == name)
            && (session.owner == nil || session.owner == owner)
    }
}
