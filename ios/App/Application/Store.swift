import Foundation
import Combine

// 切走又返回时，凭据和账本选择可能与之前完全相同。访问标识只保存在内存。
struct SpaceVisit: Equatable {
    let id: UUID
    let local: Bool
    let session: Session?
}

// 负责会话切换和操作互斥，跨空间时统一清理账本与待办状态。
@MainActor
final class Store: ObservableObject {
    @Published private var credentials: SessionStore
    @Published private(set) var spaces: SpaceStore
    var cloudSession: Session? { credentials.current }
    var session: Session? { isLocal ? nil : cloudSession }
    var needsCredentialSave: Bool { credentials.needsSave }
    var credentialReadIssue: String? { credentials.restoreIssue }

    @Published private(set) var showRecoveryReminder = false
    @Published private(set) var family: FamilyInfo?
    @Published private(set) var busy = false
    @Published private(set) var slowOperation = false
    @Published private(set) var saving = false
    @Published var ledgerSync = WorkspaceSync()
    @Published var bookNotice: String?
    @Published var error: String?

    @Published var todoState = TodoState()
    var pendingCopies = [String: String]()
    var visit: SpaceVisit { SpaceVisit(id: spaces.visitID, local: isLocal, session: session) }

    private var familyRead = UUID()
    private var verifiedAt: ContinuousClock.Instant?
    private let client: SpaceClient

    init(spaces: SpaceStore = .device, load: () throws -> Session? = Vault.load,
         save: @escaping (Session?) throws -> Void = Vault.save,
         transport: @escaping SpaceClient.Transport = SpaceClient.send) {
        self.spaces = spaces
        self.credentials = SessionStore(load: load, save: save)
        self.client = SpaceClient(transport: transport)
        if !spaces.isLocal { self.error = credentials.restoreIssue }
    }

    func run(todoRequest: String? = nil, _ action: () async throws -> Void) async {
        // 首笔待办入队到异步任务启动之间也要独占写入，避免刷新抢占导致队列滞留。
        guard !busy, todoState.queue.first?.command.request == todoRequest else { return }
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
            self.error = (error as? LocalIssue)?.message ?? (error as? Failure)?.message ?? "操作未完成，请稍后重试"
        }
    }

    func runSaving(todoRequest: String? = nil, _ action: () async throws -> Void) async {
        await run(todoRequest: todoRequest) {
            saving = true
            defer { saving = false }
            try await action()
        }
    }

    // 认证请求使用显式地址，其余请求只访问当前会话绑定的服务器。
    func request<Response: Decodable>(_ path: String, _ method: String, _ body: Data? = nil,
                                              loginBase: URL? = nil) async throws -> Response {
        let data = try await response(path, method, body, loginBase: loginBase)
        guard let result = try? JSONDecoder().decode(Response.self, from: data) else { throw Failure.invalidResponse }
        return result
    }

    func response(_ path: String, _ method: String, _ body: Data? = nil,
                  loginBase: URL? = nil, revision: Int? = nil, version: String? = nil) async throws -> Data {
        let expected = visit
        // 即使钥匙串仍有登录态，本机访问也没有 HTTP 能力。
        guard !expected.local else { throw LocalIssue("请先切换到云端空间。") }
        do {
            let data = try await client.data(path, method, body, session: expected.session, loginBase: loginBase,
                                             revision: revision, version: version,
                                             contentType: path.hasPrefix("excel/") ? LedgerExcel.mime : "application/json",
                                             responseType: path == "excel" ? LedgerExcel.mime : "application/json",
                                             access: path == "family" ? nil : family?.access?.version)
            guard expected == visit else { throw CancellationError() }
            if path.hasPrefix("excel") || path.hasPrefix("copies") || path == "todos" {
                try await confirmAccess(expected)
            }
            return data
        } catch {
            // 切换空间后，旧请求的失败和撤权通知也不能影响新会话。
            guard expected == visit else { throw CancellationError() }
            guard let rejection = error as? SpaceClient.Rejection else { throw error }
            if rejection.status == 401, expected.session != nil {
                try clearRevokedSession()
                throw Failure("登录已失效，请重新登录、加入家庭或使用恢复码")
            }
            if rejection.status == 410, expected.session?.link != nil {
                try returnToPersonal(removed: true)
                throw Failure("家庭身份已失效，已返回个人账本")
            }
            if rejection.status == 403, shared, family?.access != nil {
                invalidateAuthorization()
                throw Failure("权限已变化，请重新核对可用功能。")
            }
            var failure = SpaceClient.failure(rejection.status, path: path, method: method)
            failure.status = rejection.status
            throw failure
        }
    }

    // 账户总额按当前登录身份汇总，个人账本不会与家庭共享。
    var assetScope: String {
        if isLocal { return "本机" }
        return shared ? "家庭" : "个人"
    }

    // MARK: - 登录与本机凭据

    func login(_ address: String, username: String, password: String, register: Bool) async throws {
        guard username.trimmed.validName, (8...128).contains(password.unicodeScalars.count),
              !password.trimmed.isEmpty else { throw Failure("请输入账号和 8 到 128 位密码") }
        try await authenticate(address, register ? "register" : "login",
                               ["username": username.trimmed, "password": password, "device": deviceLabel])
    }

    func enter(_ address: String, _ name: String, _ code: String?) async throws {
        guard name.trimmed.validName else { throw Failure("请输入 1 到 32 个字符的昵称") }
        var fields = ["name": name.trimmed]
        if let code {
            let invite = code.trimmed.uppercased()
            guard invite.isFamilyCode(length: 20) else { throw Failure("请输入 20 位家庭邀请码") }
            fields["code"] = invite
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
            let inviteVersion, recoveryVersion: UUID?
            let personal: Bool?
        }

        let base = try Session.apiBase(address)
        let auth: Auth = try await request(path, "POST", JSONEncoder().encode(fields), loginBase: base)
        let next = Session(base: base, token: auth.token, code: auth.code, name: auth.name,
                           owner: auth.owner, recoveryCode: auth.recoveryCode, personal: auth.personal,
                           inviteVersion: auth.inviteVersion, recoveryVersion: auth.recoveryVersion)
        let personal = ["login", "register"].contains(path)
        guard next.valid, (auth.personal == true) == personal, auth.owner == (path != "join"),
              (auth.owner && !personal) == (auth.recoveryCode != nil),
              fields["name"].map({ $0 == auth.name }) ?? true,
              fields["code"].map({ $0 == auth.code }) ?? true,
              fields["recoveryCode"].map({ $0 == auth.recoveryCode }) ?? true else {
            throw Failure.invalidResponse
        }
        switchSpace(local: false)
        showRecoveryReminder = path == "create"
        try persist(next)
    }

    func deferRecoveryReminder() {
        showRecoveryReminder = false
    }

    private func persist(_ next: Session) throws {
        guard next.valid else { throw Failure.invalidResponse }
        // 服务器已提交，即使钥匙串暂时不可写也保留新码供用户立即备份。
        do {
            try credentials.accept(next)
        } catch {
            if next.personal == true {
                throw Failure("钥匙串写入失败，请重试保存。重新打开后可能需要再次登录")
            }
            throw Failure("操作已生效，钥匙串写入失败。请立即备份家庭凭据，重新打开后可能需要再次登录")
        }
    }

    // 只标记当前会话是否需要落盘，不另存旧令牌、旧码或待重放的请求。
    func saveCurrent(_ current: Session) throws {
        guard !isLocal else { throw Failure.invalidResponse }
        try credentials.persist(current)
    }

    func retryCredentialSave() {
        guard !busy, needsCredentialSave, let session else { return }
        do {
            try saveCurrent(session)
        } catch {
            self.error = "本机凭据仍未保存，请解锁设备后重试。当前登录不受影响。"
        }
    }

    func switchSpace(local: Bool, remember: Bool = true) {
        spaces.enter(local: local, remember: remember)
        error = nil
        showRecoveryReminder = false
        familyRead = UUID()
        verifiedAt = nil
        family = nil
        ledgerSync.initialRead?.cancel()
        ledgerSync = WorkspaceSync()
        todoState = TodoState()
        pendingCopies.removeAll()
        bookNotice = nil
    }

    private func reset() {
        switchSpace(local: false)
        credentials.discard()
    }

    private func clearRevokedSession() throws {
        switchSpace(local: false)
        do {
            try credentials.clear(revoked: true)
        } catch {
            throw Failure("会话已失效，本机凭据清理失败，请解锁设备后重试")
        }
    }

    func leave() {
        guard !isLocal else { return }
        do {
            try credentials.clear(revoked: false)
            switchSpace(local: false)
        } catch {
            self.error = "未能清理本机凭据，请重试"
        }
    }

    // MARK: - 个人账号与关联家庭

    func linkFamily(name: String, code: String?, requestID: UUID) async throws {
        struct Joined: Decodable {
            let code: String
            let recoveryCode: String?
            let inviteVersion, recoveryVersion: UUID?
        }

        guard session?.personal == true, name.trimmed.validName else { throw Failure("请填写家庭昵称") }
        var fields = ["name": name.trimmed, "id": requestID.uuidString]
        if let code {
            guard code.isFamilyCode(length: 20) else { throw Failure("请核对家庭邀请码") }
            fields["code"] = code
        }
        let path = code == nil ? "spaces/create" : "spaces/join"
        let data = try await response(path, "POST", JSONEncoder().encode(fields))
        guard let access = try? JSONDecoder().decode(Joined.self, from: data),
              let link = try? JSONDecoder().decode(FamilyLink.self, from: data),
              link.name == name.trimmed, link.owner == (code == nil), link.owner == (access.recoveryCode != nil),
              access.code.isFamilyCode(length: 20), code == nil || code == access.code else {
            throw Failure.invalidResponse
        }
        try openFamily(link, keys: FamilyKeys(code: access.code, recoveryCode: access.recoveryCode,
                                             pending: nil, selectedBookID: nil, inviteVersion: access.inviteVersion,
                                             recoveryVersion: access.recoveryVersion))
    }

    func switchFamily(_ link: FamilyLink) throws {
        guard family?.links?.contains(link) == true else { throw Failure("请刷新家庭列表") }
        try openFamily(link, keys: session?.savedKeys?[link.id])
    }

    private func openFamily(_ link: FamilyLink, keys: FamilyKeys?) throws {
        guard let current = session, current.personal == true else { throw Failure.invalidResponse }
        var next = Session(base: current.base, token: current.token, code: keys?.code ?? "",
                           name: link.name, owner: link.owner, recoveryCode: link.owner ? keys?.recoveryCode : nil,
                           link: link, personalName: current.name, personalBook: current.selectedBookID,
                           savedKeys: current.savedKeys, invitePending: link.owner ? keys?.pending : nil, selectedBookID: keys?.selectedBookID,
                           inviteVersion: keys?.inviteVersion, recoveryVersion: keys?.recoveryVersion)
        next.requiresAccess = current.requiresAccess
        next.savedKeys?[link.id] = nil
        guard next.valid else { throw Failure.invalidResponse }
        reset()
        showRecoveryReminder = link.owner && link.title == nil
        try persist(next)
    }

    func returnToPersonal(removed: Bool = false) throws {
        guard let current = session, let link = current.link else { throw Failure.invalidResponse }
        var keys = current.savedKeys ?? [:]
        if !removed {
            keys[link.id] = FamilyKeys(code: current.code, recoveryCode: current.recoveryCode,
                                       pending: current.invitePending, selectedBookID: current.selectedBookID,
                                       inviteVersion: current.inviteVersion, recoveryVersion: current.recoveryVersion)
        }
        let next = Session(base: current.base, token: current.token, code: "", name: current.personalName,
                           owner: true, personal: true, savedKeys: keys, selectedBookID: current.personalBook,
                           requiresAccess: current.requiresAccess)
        guard next.valid else { throw Failure.invalidResponse }
        reset()
        try persist(next)
    }

    // MARK: - 家庭成员与访问权限

    func loadFamily() async throws {
        guard var current = session else { throw Failure("请重新登录") }
        let requestID = UUID()
        familyRead = requestID
        let info: FamilyInfo = try await request("family", "GET")
        guard requestID == familyRead else { throw CancellationError() }
        guard info.belongs(to: current), family?.access == nil || info.access != nil else {
            throw Failure.invalidResponse
        }
        if let old = family?.access, old != info.access {
            invalidateAuthorization()
        }
        if info.access != nil { current.requiresAccess = true }
        if current.owner != info.owner {
            current.name = info.name
            current.owner = info.owner
            current.link?.owner = info.owner
            current.recoveryCode = nil
            if !info.owner { current.invitePending = nil }
        }
        if info.owner, let profile = info.profile {
            if profile.inviteVersion != current.inviteVersion { current.invitePending = true }
            if profile.recoveryVersion != current.recoveryVersion { current.recoveryCode = nil }
        }
        if current != session { try persist(current) }
        verifiedAt = .now
        if family != info { family = info }
    }

    private func accessExpired(at now: ContinuousClock.Instant) -> Bool {
        guard !isLocal, family?.access != nil, let verifiedAt else { return false }
        return now - verifiedAt >= .seconds(60)
    }

    // 回前台时通知回调可能先于 SpaceHome 的授权检查。旧页面不能消费新页面还要用的目标。
    func canRouteReminder(_ id: String, now: ContinuousClock.Instant = .now) -> Bool {
        guard let space = reminderSpace else { return false }
        // 跨空间仍交给 followReminder 验证，云端断网时也能打开本机通知。
        if !id.hasPrefix("todo/" + space + "/") { return true }
        return !accessExpired(at: now) && (hasLoadedEntries || todoState.standalone != nil)
    }

    // 断网或长时间挂起时，不让过期的云端授权一直维持可见快照。
    func expireAccessIfNeeded(now: ContinuousClock.Instant = .now) {
        if accessExpired(at: now) { invalidateAuthorization() }
    }

    // 已发出的读取可能比撤权更晚抵达。后台解码完成后再次验证，再允许发布。
    func confirmAccess(_ expected: SpaceVisit) async throws {
        guard expected == visit else { throw CancellationError() }
        guard family?.access != nil else { return }
        try await loadFamily()
        guard expected == visit else { throw CancellationError() }
    }

    private func invalidateAuthorization() {
        if let space = reminderSpace {
            TodoReminders.shared.update(nil, space: space, removing: [space])
        }
        switchSpace(local: false)
    }

    func rotateRecovery() async throws {
        struct Recovery: Decodable {
            let recoveryCode: String
            let recoveryVersion: UUID?
        }

        guard var current = session, current.personal != true, current.owner == true else { throw Failure("仅创建人可重置恢复码") }
        let previous = current.recoveryCode
        current.recoveryCode = nil
        try credentials.prepareRotation(current)
        do {
            let result: Recovery = try await request("recovery", "POST", Data("{}".utf8))
            current.recoveryCode = result.recoveryCode
            current.recoveryVersion = result.recoveryVersion
            guard current.valid, result.recoveryCode != previous else { throw Failure.invalidResponse }
        } catch {
            guard session?.token == current.token else { throw error }
            throw Failure("无法确认恢复码更新结果。请保持登录，重新生成恢复码并妥善保存")
        }
        try persist(current)
    }

    func rotateInvite(permissions: Set<Capability>? = nil, revision: UUID? = nil) async throws {
        try await updateInvite(removing: nil, permissions: permissions, revision: revision)
    }

    func removeMember(_ id: String) async throws {
        guard family?.members.contains(where: { $0.id == id && !$0.current && !$0.owner }) == true else {
            throw Failure("未找到可移除的成员，请刷新后重试")
        }
        if family?.owner == false && allows(.members) {
            _ = try await response("members/" + id, "DELETE")
            try await loadFamily()
            try await syncWorkspace()
            return
        }
        try await updateInvite(removing: id)
    }

    private func updateInvite(removing id: String?, permissions: Set<Capability>? = nil, revision: UUID? = nil) async throws {
        struct Invite: Decodable {
            let code: String
            let inviteVersion: UUID?
        }

        guard var current = session, current.personal != true, current.owner == true else { throw Failure("仅创建人可管理家庭邀请") }
        current.invitePending = true
        try credentials.prepareRotation(current)
        do {
            let result: Invite
            if let id {
                result = try await request("members/" + id, "DELETE")
            } else {
                struct Scope: Encodable { let permissions: Set<Capability>; let revision: String? }
                let payload = try permissions.map { try JSONEncoder().encode(Scope(permissions: $0, revision: revision?.uuidString.lowercased())) }
                result = try await request("invite", "POST", payload ?? Data("{}".utf8))
            }
            guard result.code.isFamilyCode(length: 20), result.code.hasPrefix(current.link?.family ?? String(current.code.prefix(8))),
                  result.code != current.code else { throw Failure.invalidResponse }
            current.code = result.code
            current.inviteVersion = result.inviteVersion
            current.invitePending = nil
        } catch {
            guard session?.token == current.token else { throw error }
            if id != nil { throw Failure("无法确认移除结果，请刷新成员列表并再次更新邀请码") }
            throw Failure("无法确认邀请码是否生效，请再次更新邀请码后再分享")
        }
        if let id {
            family?.members.removeAll { $0.id == id }
            // 服务端会匿名化原作者并递增关联流水的版本，不能沿用旧快照。
            ledgerSync.invalidateSnapshot()
        }
        try persist(current)
        if id != nil { try await syncWorkspace() }
        else if family?.access != nil { try await loadFamily() }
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
        if session?.link != nil {
            try returnToPersonal(removed: true)
        } else {
            try clearRevokedSession()
        }
    }

    // 恢复后的空间使用全新访问标识和主账本，旧草稿与缓存不再可见。
    func restoreLocal(_ data: Data, password: String) async throws {
        guard session == nil else { throw LocalIssue("请先进入本机空间。") }
        let original = visit
        try await spaces.localAccess().restore(data, password: password)
        guard original == visit else { throw CancellationError() }
        spaces.select(nil)
        switchSpace(local: true)
        bookNotice = "本机账本已从备份恢复。"
    }

    func selectBook(_ id: String) {
        guard hasSpace, books.contains(where: { $0.id == id && !$0.archived }) else {
            error = "账本已不可用，请刷新后重试"
            return
        }
        bookNotice = nil
        if isLocal {
            spaces.select(id)
            return
        }
        guard var current = session else { return }
        current.selectedBookID = id
        do {
            try credentials.accept(current)
        } catch {
            self.error = "已切换账本，但本机未能记住选择。下次打开请重新选择"
        }
    }
}
