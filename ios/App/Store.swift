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
    @Published private(set) var needsCredentialSave = false
    @Published private(set) var showRecoveryReminder = false
    @Published private(set) var family: FamilyInfo?
    @Published private(set) var snapshot: WorkspaceSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var slowOperation = false
    @Published private(set) var saving = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var refreshFailed = false
    @Published private(set) var initialCancelled = false
    @Published private(set) var initialRead: Task<Void, Error>?
    @Published var bookNotice: String?
    @Published var error: String?

    var pendingCopies = [String: String]()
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
        // 立即防重，只有耗时操作才显示进度，结束时撤销本次计时。
        let progress = Task {
            try await Task.sleep(for: .milliseconds(350))
            try Task.checkCancellation()
            slowOperation = true
        }
        defer {
            progress.cancel()
            slowOperation = false
            busy = false
        }
        do {
            try await action()
        } catch is CancellationError {
            return
        } catch {
            self.error = (error as? Failure)?.message ?? "操作未完成，请稍后重试"
        }
    }

    func runSaving(_ action: () async throws -> Void) async {
        await run {
            saving = true
            defer { saving = false }
            try await action()
        }
    }

    // 认证请求使用显式地址，其余请求只访问当前会话绑定的服务器。
    private func request<Response: Decodable>(_ path: String, _ method: String, _ body: Data? = nil,
                                              loginBase: URL? = nil) async throws -> Response {
        let data = try await response(path, method, body, loginBase: loginBase)
        guard let result = try? JSONDecoder().decode(Response.self, from: data) else { throw Failure.invalidResponse }
        return result
    }

    private func response(_ path: String, _ method: String, _ body: Data? = nil,
                          loginBase: URL? = nil, revision: Int? = nil, version: String? = nil) async throws -> Data {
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
        if let version { request.setValue(version, forHTTPHeaderField: "X-Workspace-Version") }
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            guard expected == session, !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { throw CancellationError() }
            var failure = LedgerHTTP.unavailable(method)
            failure.interrupted = true
            throw failure
        }

        // 切换家庭后，旧请求的成功结果和失效通知都不能影响新会话。
        guard expected == session else { throw CancellationError() }
        if method == "GET" { try Task.checkCancellation() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.invalidResponse }
        if http.statusCode == 401, expected != nil {
            try clearRevokedSession()
            throw Failure("登录已失效，请重新加入家庭或使用恢复码")
        }
        guard http.statusCode == 200 else {
            var failure = LedgerHTTP.failure(http.statusCode, path: path, method: method)
            failure.status = http.statusCode
            throw failure
        }
        guard http.mimeType == "application/json" else { throw Failure.invalidResponse }
        return data
    }

    // MARK: - 登录与本机凭据

    // 预读只影响表单，旧服务、断网或登录状态变化都交由正式提交时校验。
    func requiresCreateKey(at address: String) async -> Bool? {
        struct Setup: Decodable { let requiresCreateKey: Bool }

        guard session == nil, let base = try? Session.apiBase(address) else { return nil }
        let setup: Setup? = try? await request("setup", "GET", loginBase: base)
        return setup?.requiresCreateKey
    }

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
        showRecoveryReminder = path == "create"
        try persist(next)
    }

    func deferRecoveryReminder() {
        showRecoveryReminder = false
    }

    private func persist(_ next: Session) throws {
        guard next.valid else { throw Failure.invalidResponse }
        // 服务器已提交，即使钥匙串暂时不可写也保留新码供用户立即备份。
        session = next
        do {
            try saveCurrent(next)
        } catch {
            throw Failure("操作已生效，钥匙串写入失败。请立即备份家庭凭据，重新打开后可能需要再次登录")
        }
    }

    // 只标记当前会话是否需要落盘，不另存旧令牌、旧码或待重放的请求。
    func saveCurrent(_ current: Session) throws {
        guard current == session, current.valid else { throw Failure.invalidResponse }
        do {
            try save(current)
            needsCredentialSave = false
        } catch {
            needsCredentialSave = true
            throw Failure("本机凭据保存失败，请解锁设备后重试")
        }
    }

    func retryCredentialSave() {
        guard !busy, needsCredentialSave, let session else { return }
        do {
            try saveCurrent(session)
        } catch {
            self.error = "本机凭据仍未保存，请解锁设备后重试。当前登录不受影响。"
        }
    }

    private func reset() {
        session = nil
        needsCredentialSave = false
        showRecoveryReminder = false
        family = nil
        snapshot = nil
        pendingCopies.removeAll()
        initialRead?.cancel()
        initialCancelled = false
        lastSync = nil
        refreshFailed = false
        bookNotice = nil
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
        needsCredentialSave = false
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
            snapshot = nil
        }
        try persist(current)
        if id != nil { try await syncWorkspace() }
    }

    // 注销整家前分别重新核对成员和账目。读回失败时不生成可确认的删除提示。
    func familyDeletionWarning() async throws -> String {
        guard session?.owner == true else { throw Failure("仅创建者可删除家庭账本") }
        try await loadFamily()
        guard family?.members.count == 1 else { throw Failure("请先移除其他成员，再注销并删除家庭账本") }
        try await syncWorkspace()
        guard let workspace else { throw Failure("请先同步家庭账本") }
        return "将永久删除 \(workspace.books.count)\u{00A0}个账本、\(workspace.accounts.count)\u{00A0}个账户和 \(workspace.entries.count)\u{00A0}笔流水。预算、转账和调账也将删除，无法撤销。"
    }

    func deleteAccount(confirmedVersion: UUID? = nil) async throws {
        let data = try await response("me", "DELETE", version: confirmedVersion?.uuidString.lowercased())
        guard let result = try? JSONDecoder().decode([String: String].self, from: data),
              result.isEmpty else { throw Failure.invalidResponse }
        try clearRevokedSession()
    }

    // MARK: - 家庭账本

    func refresh() async {
        await run {
            guard session != nil else { return }
            if snapshot != nil {
                do {
                    try await syncWorkspace()
                } catch let failure as Failure where refreshFailed && (failure.interrupted || failure.status == 408 || (failure.status ?? 0) >= 500) {
                    // 保留旧数据时，网络故障只显示同步时间和重试按钮，不再叠加阻塞弹窗。
                    return
                }
                return
            }

            // 只允许取消首次读取，取消传递给 URLSession，写请求不共享这个句柄。
            initialCancelled = false
            let read = Task { try await syncWorkspace() }
            initialRead = read
            defer { initialRead = nil }
            try await withTaskCancellationHandler {
                try await read.value
            } onCancel: {
                read.cancel()
            }
        }
    }

    func cancelInitialRead() {
        guard let initialRead, snapshot == nil else { return }
        initialCancelled = true
        initialRead.cancel()
    }

    // 网络、后台解码与回读之间都可能切换会话。只有仍基于原快照的结果才允许发布。
    func syncWorkspace(_ path: String = "workspace", _ method: String = "GET", _ body: Data? = nil,
                       revision: Int? = nil, selecting: String? = nil,
                       verify: (LedgerWorkspace) throws -> Void = { _ in }) async throws {
        let previous = snapshot
        let expected = session
        let version = previous?.version?.uuidString.lowercased()

        func decode(_ data: Data, against base: WorkspaceSnapshot?) async throws -> WorkspaceSnapshot? {
            let result = try? await WorkspaceSnapshot.decode(data, previous: base)
            guard session == expected, previous === snapshot else { throw CancellationError() }
            if method == "GET" { try Task.checkCancellation() }
            return result
        }

        do {
            let data = try await response(path, method, body, revision: revision, version: version ?? "full")
            var next = try await decode(data, against: previous)
            if next == nil, version != nil {
                // 后续读取无法证明预算属于原复制批次，必须保留待核对请求。
                if path == "workspace/budgets/copy" { throw LedgerHTTP.unavailable(method) }
                let full = try await response("workspace", "GET", version: "full")
                next = try await decode(full, against: nil)
            }
            guard let next else { throw Failure.invalidResponse }
            try verify(next.value)
            try apply(next, selecting: selecting)
        } catch {
            if method == "GET", previous != nil, previous === snapshot, expected == session,
               !(error is CancellationError), !Task.isCancelled {
                refreshFailed = true
            }
            throw error
        }
    }

    func apply(_ next: WorkspaceSnapshot, selecting preferred: String? = nil) throws {
        guard let session else { throw CancellationError() }
        let value = next.value
        if next !== snapshot { snapshot = next }
        lastSync = Date()
        refreshFailed = false
        initialCancelled = false

        // 刷新也能确认先前超时的复制结果。之后删除整期预算再复制应使用新请求标识。
        if !pendingCopies.isEmpty {
            for budget in value.budgets {
                pendingCopies[budget.bookId + "/" + budget.period] = nil
            }
        }

        // 当前账本被家人归档或删除时，回到主账本并清除已经失效的选择。
        let selection = preferred ?? session.selectedBookID
        if let selection, let book = value.book(preferred: selection) {
            let previous = session.selectedBookID ?? value.books.first(where: \.primary)?.id
            if book.id != previous {
                selectBook(book.id)
                if book.id != selection {
                    let reason = value.books.contains { $0.id == selection } ? "已归档" : "已删除"
                    bookNotice = "原账本" + reason + "，已切换到「" + book.name + "」"
                }
            }
        }
    }

    func selectBook(_ id: String) {
        guard var current = session, books.contains(where: { $0.id == id && !$0.archived }) else {
            error = "账本已不可用，请刷新后重试"
            return
        }
        bookNotice = nil
        current.selectedBookID = id
        session = current
        do {
            try saveCurrent(current)
        } catch {
            self.error = "已切换账本，但本机未能记住选择。下次打开请重新选择"
        }
    }
}
