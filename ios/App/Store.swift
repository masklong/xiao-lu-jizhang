import Foundation
import Combine
import Security

enum Vault {
    private static var account: String {
        #if DEBUG && targetEnvironment(simulator)
        // 每轮界面测试独占登录凭据，同一轮重启仍读取同一会话。
        if let value = ProcessInfo.processInfo.environment["LEDGER_TEST_SESSION"],
           let testID = UUID(uuidString: value) {
            return "session." + testID.uuidString
        }
        #endif
        return "session"
    }

    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "FamilyLedger",
         kSecAttrAccount as String: account]
    }

    static func load() throws -> Session? {
        var options = query
        options[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(options as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw Failure("无法读取钥匙串，请解锁设备后重新打开")
        }
        return try JSONDecoder().decode(Session.self, from: data)
    }

    static func save(_ session: Session?) throws {
        guard let session else {
            let result = SecItemDelete(query as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(result) else { throw Failure("无法退出，请重试") }
            return
        }
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(session),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard SecItemUpdate(query as CFDictionary, values as CFDictionary) == errSecSuccess else {
                throw Failure("钥匙串更新失败")
            }
        } else if status != errSecSuccess { throw Failure("钥匙串保存失败") }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var session: Session?
    @Published private(set) var family: FamilyInfo?
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var hasLoadedEntries = false
    @Published private(set) var busy = false
    @Published var error: String?

    private let transport: LedgerHTTP.Transport
    private let save: (Session?) throws -> Void

    init(load: () throws -> Session? = Vault.load,
         save: @escaping (Session?) throws -> Void = Vault.save,
         transport: @escaping LedgerHTTP.Transport = LedgerHTTP.send) {
        self.save = save
        self.transport = transport
        do {
            if let stored = try load() {
                guard stored.valid else { throw Failure("登录信息已损坏，请重新加入或恢复家庭") }
                session = stored
            }
        } catch {
            self.error = (error as? Failure)?.message ?? "登录信息无法读取，请重新加入或恢复家庭"
        }
    }

    func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await action()
        } catch is CancellationError {
            return
        } catch {
            self.error = (error as? Failure)?.message ?? "操作未完成，请稍后重试"
        }
    }

    // 认证请求使用显式地址，其余请求只访问当前会话绑定的服务器。
    private func request<Response: Decodable>(_ path: String, _ method: String, _ body: Data? = nil,
                                              loginBase: URL? = nil, revision: Int? = nil) async throws -> Response {
        try Task.checkCancellation()
        let expected = session
        guard let base = loginBase ?? expected?.base, loginBase == nil || expected == nil else {
            throw Failure("登录状态已变化，请重试")
        }
        let url = base.appendingPathComponent(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = expected?.token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            guard expected == session, !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { throw CancellationError() }
            throw LedgerHTTP.unavailable(method)
        }

        // 切换家庭后，旧请求的成功结果和失效通知都不能影响新会话。
        guard expected == session else { throw CancellationError() }
        if method == "GET" { try Task.checkCancellation() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.invalidResponse }
        if http.statusCode == 401, expected != nil {
            try clearRevokedSession()
            throw Failure("登录已失效，请重新加入家庭或使用恢复码")
        }
        guard http.statusCode == 200 else { throw LedgerHTTP.failure(http.statusCode, path: path, method: method) }
        guard http.mimeType == "application/json",
              let result = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidResponse
        }
        return result
    }

    // MARK: - 登录与本机凭据

    func enter(_ address: String, _ name: String, _ code: String?, createKey: String? = nil) async throws {
        guard name.trimmed.validName else { throw Failure("请输入 1 到 32 个字符的昵称") }
        var fields = ["name": name.trimmed]
        if let code {
            let invite = code.trimmed.uppercased()
            guard invite.isFamilyCode(length: 20) else { throw Failure("请输入 20 位家庭邀请码") }
            fields["code"] = invite
        } else if let key = createKey?.trimmed, !key.isEmpty {
            fields["createKey"] = key
        }
        try await authenticate(address, code == nil ? "create" : "join", fields)
    }

    func recover(_ address: String, _ recoveryCode: String) async throws {
        let code = recoveryCode.trimmed.uppercased()
        guard code.isFamilyCode(length: 32) else { throw Failure("请输入 32 位恢复码") }
        try await authenticate(address, "recover", ["recoveryCode": code])
    }

    private func authenticate(_ address: String, _ path: String, _ fields: [String: String]) async throws {
        struct Auth: Decodable {
            let token, code, name: String
            let owner: Bool
            let recoveryCode: String?
        }

        let base = try Session.apiBase(address)
        let auth: Auth = try await request(path, "POST", JSONEncoder().encode(fields), loginBase: base)
        let next = Session(base: base, token: auth.token, code: auth.code, name: auth.name,
                           owner: auth.owner, recoveryCode: auth.recoveryCode)
        guard next.valid, auth.owner == (path != "join"), auth.owner == (auth.recoveryCode != nil),
              fields["name"].map({ $0 == auth.name }) ?? true,
              fields["code"].map({ $0 == auth.code }) ?? true,
              fields["recoveryCode"].map({ $0 == auth.recoveryCode }) ?? true else {
            throw Failure.invalidResponse
        }
        try persist(next)
    }

    private func persist(_ next: Session) throws {
        guard next.valid else { throw Failure.invalidResponse }
        // 服务器已提交，即使钥匙串暂时不可写也保留新码供用户立即备份。
        session = next
        do {
            try save(next)
        } catch {
            throw Failure("操作已生效，钥匙串写入失败。请立即备份家庭凭据，重新打开后可能需要再次登录")
        }
    }

    private func reset() {
        session = nil
        family = nil
        entries = []
        hasLoadedEntries = false
    }

    private func clearRevokedSession() throws {
        reset()
        do {
            try save(nil)
        } catch {
            throw Failure("会话已失效，本机凭据清理失败，请解锁设备后重试")
        }
    }

    func leave() {
        do {
            try save(nil)
            reset()
        } catch {
            self.error = "未能清理本机凭据，请重试"
        }
    }

    // MARK: - 家庭成员与访问权限

    func loadFamily() async throws {
        guard var current = session else { throw Failure("请重新登录") }
        let info: FamilyInfo = try await request("family", "GET")
        guard info.belongs(to: current) else { throw Failure.invalidResponse }
        family = info
        if current.owner == nil {
            current.name = info.name
            current.owner = info.owner
            try persist(current)
        }
    }

    // 将旧码失效状态先写入钥匙串，响应丢失或应用中断后也不能再把旧码当成有效凭据。
    private func prepareRotation(_ pending: Session) throws {
        try Task.checkCancellation()
        do {
            try save(pending)
        } catch {
            throw Failure("无法写入钥匙串，尚未提交操作。请解锁设备后重试")
        }
        session = pending
    }

    func rotateRecovery() async throws {
        struct Recovery: Decodable {
            let recoveryCode: String
        }

        guard var current = session, current.owner == true else { throw Failure("仅创建人可重置恢复码") }
        let previous = current.recoveryCode
        current.recoveryCode = nil
        try prepareRotation(current)
        do {
            let result: Recovery = try await request("recovery", "POST", Data("{}".utf8))
            current.recoveryCode = result.recoveryCode
            guard current.valid, result.recoveryCode != previous else { throw Failure.invalidResponse }
        } catch {
            guard session?.token == current.token else { throw error }
            throw Failure("无法确认恢复码更新结果。请保持登录，重新生成恢复码并妥善保存")
        }
        try persist(current)
    }

    func rotateInvite() async throws {
        try await updateInvite(removing: nil)
    }

    func removeMember(_ id: String) async throws {
        guard family?.members.contains(where: { $0.id == id && !$0.current && !$0.owner }) == true else {
            throw Failure("未找到可移除的成员，请刷新后重试")
        }
        try await updateInvite(removing: id)
    }

    private func updateInvite(removing id: String?) async throws {
        struct Invite: Decodable {
            let code: String
        }

        guard var current = session, current.owner == true else { throw Failure("仅创建人可管理家庭邀请") }
        current.invitePending = true
        try prepareRotation(current)
        do {
            let result: Invite
            if let id {
                result = try await request("members/" + id, "DELETE")
            } else {
                result = try await request("invite", "POST", Data("{}".utf8))
            }
            guard result.code.isFamilyCode(length: 20), result.code.prefix(8) == current.code.prefix(8),
                  result.code != current.code else { throw Failure.invalidResponse }
            current.code = result.code
            current.invitePending = nil
        } catch {
            guard session?.token == current.token else { throw error }
            if id != nil { throw Failure("无法确认移除结果，请刷新成员列表并再次更新邀请码") }
            throw Failure("无法确认邀请码是否生效，请再次更新邀请码后再分享")
        }
        if let id {
            family?.members.removeAll { $0.id == id }
            // 服务端会匿名化原作者并递增关联流水的版本，不能沿用旧快照。
            entries = []
            hasLoadedEntries = false
        }
        try persist(current)
        if id != nil { try await loadEntries() }
    }

    func deleteAccount() async throws {
        let result: [String: String] = try await request("me", "DELETE")
        guard result.isEmpty else { throw Failure.invalidResponse }
        try clearRevokedSession()
    }

    // MARK: - 流水

    func refresh() async {
        await run {
            guard session != nil else { return }
            try await loadEntries()
        }
    }

    private func loadEntries() async throws {
        let records: [Entry] = try await request("entries", "GET")
        guard records.allSatisfy(\.validRecord), Set(records.map(\.id)).count == records.count else {
            throw Failure.invalidResponse
        }
        entries = records
        hasLoadedEntries = true
    }

    func change(_ item: Entry, method: String) async throws {
        guard item.validFields else { throw Failure("请检查金额、日期、分类和备注") }
        let path: String
        let revision: Int?
        switch method {
        case "POST":
            path = "entries"
            revision = nil
        case "PUT", "DELETE":
            guard let version = item.revision, version > 0 else { throw Failure("版本信息缺失，请刷新后重试") }
            path = "entries/" + item.id
            revision = version
        default:
            throw Failure("不支持此操作")
        }
        if method == "DELETE" {
            let result: [String: String] = try await request(path, method, revision: revision)
            guard result.isEmpty else { throw Failure.invalidResponse }
            entries.removeAll { $0.id == item.id }
            return
        }

        let saved: Entry = try await request(path, method, JSONEncoder().encode(item), revision: revision)
        guard saved.validRecord, saved.id == item.id, saved.amount == item.amount, saved.kind == item.kind,
              saved.category == item.category, saved.date == item.date, saved.note == item.note,
              let savedVersion = saved.revision, savedVersion > (revision ?? 0) else { throw Failure.invalidResponse }
        if let index = entries.firstIndex(where: { $0.id == saved.id }) {
            entries[index] = saved
        } else {
            entries.insert(saved, at: 0)
        }
    }
}
