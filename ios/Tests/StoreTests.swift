import XCTest
@testable import FamilyLedger

// 通过注入的内存钥匙串和 HTTP 应答验证客户端，不接触设备中的真实家庭。
@MainActor
final class StoreTests: XCTestCase {
    private let address = "https://ledger.example.test"
    private let ownerID = "41389bc1-29e0-4f35-9317-a25ccc811b62"
    private let guestID = "5f431377-b9dc-4c44-912a-6c25965ab970"
    private let invite = "AABBCCDD" + String(repeating: "1", count: 12)
    private let recovery = "AABBCCDD" + String(repeating: "2", count: 24)
    private let token = String(repeating: "t", count: 43)

    private func owner() throws -> Session {
        Session(base: try Session.apiBase(address), token: token, code: invite,
                name: "爸爸", owner: true, recoveryCode: recovery)
    }

    private func authentication(owner: Bool = true) -> [String: Any] {
        var response: [String: Any] = ["token": token, "code": invite, "owner": owner,
                                       "name": owner ? "爸爸" : "妈妈"]
        if owner { response["recoveryCode"] = recovery }
        return response
    }

    private func family() -> [String: Any] {
        let members: [[String: Any]] = [
            ["id": ownerID, "name": "爸爸", "owner": true, "current": true],
            ["id": guestID, "name": "妈妈", "owner": false, "current": false]
        ]
        return ["name": "爸爸", "owner": true, "members": members]
    }

    private let bookID = "4ca4257e-33c4-46a8-8613-4a0f265dc758"

    // v2 写入与刷新均返回同一份家庭快照，保留原有修订号、登录失效与错误恢复断言。
    private func workspace(_ records: [[String: Any]]) -> [String: Any] {
        let book: [String: Any] = ["id": bookID, "name": "家庭账本", "icon": "house.fill",
                                   "archived": false, "primary": true, "revision": 1]
        return ["books": [book], "entries": records, "accounts": [], "movements": [], "budgets": []]
    }

    private func record(revision: Int = 1, author: String = "爸爸") -> [String: Any] {
        ["id": "48f6eaa2-31c0-4f5a-8299-5734e433fbf4", "amount": 1230, "kind": "expense",
         "category": "餐饮", "date": "2024-02-29", "note": "早餐", "author": author, "revision": revision, "bookId": bookID]
    }

    private func response(_ request: URLRequest, _ payload: Any, status: Int = 200,
                          mime: String = "application/json") throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                 headerFields: ["Content-Type": mime]))
        return (try JSONSerialization.data(withJSONObject: payload), http)
    }

    func testServerAddressAndLegacySession() async throws {
        for server in ["http://ledger.example.test", "https://guest@ledger.example.test", "https://",
                       address + "?debug=yes", address + "#link", "http://127.0.0.1.example.test:1234"] {
            XCTAssertThrowsError(try Session.apiBase(server))
        }
        #if DEBUG && targetEnvironment(simulator)
        XCTAssertNoThrow(try Session.apiBase("http://127.0.0.1:1234"))
        #else
        XCTAssertThrowsError(try Session.apiBase("http://127.0.0.1:1234"))
        #endif
        let data = try JSONEncoder().encode(["base": address + "/api", "code": invite, "token": token])
        let legacy = try JSONDecoder().decode(Session.self, from: data)
        XCTAssertTrue(legacy.valid)
        var saved: Session?
        let store = Store(load: { legacy }, save: { saved = $0 }) { request in
            XCTAssertEqual(request.url?.path, "/api/family")
            return try self.response(request, self.family())
        }
        try await store.loadFamily()
        XCTAssertEqual(saved?.name, "爸爸")
        XCTAssertEqual(saved?.owner, true)
        XCTAssertNil(saved?.recoveryCode)
    }

    func testInvalidStoredSessionDoesNotSendCredentials() async {
        let store = Store(load: {
            Session(base: try Session.apiBase(self.address), token: "bad token", code: self.invite)
        }, save: { _ in XCTFail("不应覆盖钥匙串") }) { _ in
            XCTFail("无效登录信息不应发送请求")
            throw URLError(.cancelled)
        }
        await store.refresh()
        XCTAssertNil(store.session)
        XCTAssertNotNil(store.error)
    }

    func testAuthenticationSeparatesSecrets() async throws {
        var saved: Session?
        var requests: [String] = []
        let store = Store(load: { nil }, save: { saved = $0 }) { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let path = try XCTUnwrap(request.url?.path)
            requests.append(path)
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            switch path {
            case "/api/create":
                XCTAssertEqual(body, ["name": "爸爸", "createKey": "测试密钥"])
            case "/api/join":
                XCTAssertEqual(body, ["name": "妈妈", "code": self.invite])
            case "/api/recover":
                XCTAssertEqual(body, ["recoveryCode": self.recovery])
            default:
                XCTFail("未知认证接口")
            }
            return try self.response(request, self.authentication(owner: path != "/api/join"))
        }
        try await store.enter(address + "/api", " 爸爸 ", nil, createKey: "测试密钥")
        XCTAssertEqual(saved?.recoveryCode, recovery)
        store.leave()
        XCTAssertNil(saved)
        try await store.enter(address, "妈妈", invite.lowercased(), createKey: "不应发送")
        XCTAssertEqual(store.session?.owner, false)
        XCTAssertNil(saved?.recoveryCode)
        store.leave()
        try await store.recover(address, recovery.lowercased())
        XCTAssertEqual(saved?.owner, true)
        XCTAssertEqual(requests, ["/api/create", "/api/join", "/api/recover"])
    }

    func testMalformedAuthenticationIsRejectedBeforeSaving() async {
        let store = Store(load: { nil }, save: { _ in XCTFail("不应保存无效会话") }) { request in
            var auth = self.authentication()
            auth["recoveryCode"] = String(repeating: "F", count: 32)
            return try self.response(request, auth)
        }
        await store.run { try await store.enter(address, "爸爸", nil) }
        XCTAssertNil(store.session)
        XCTAssertNotNil(store.error)
    }

    func testInvitationRotationRemovalAndRecovery() async throws {
        let changedInvite = "AABBCCDD" + String(repeating: "3", count: 12)
        let finalInvite = "AABBCCDD" + String(repeating: "4", count: 12)
        let changedRecovery = "AABBCCDD" + String(repeating: "5", count: 24)
        var saved: Session?
        let store = Store(load: owner, save: { saved = $0 }) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + self.token)
            switch request.url?.path {
            case "/api/family":
                return try self.response(request, self.family())
            case "/api/invite":
                XCTAssertEqual(saved?.invitePending, true)
                return try self.response(request, ["code": changedInvite])
            case "/api/recovery":
                XCTAssertNil(saved?.recoveryCode)
                return try self.response(request, ["recoveryCode": changedRecovery])
            case "/api/members/" + self.guestID:
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(saved?.invitePending, true)
                return try self.response(request, ["code": finalInvite])
            case "/api/workspace":
                return try self.response(request, self.workspace([self.record(revision: 2, author: "已退出成员")]))
            default:
                XCTFail("未知家庭接口")
                throw URLError(.unsupportedURL)
            }
        }
        try await store.loadFamily()
        XCTAssertEqual(store.family?.members.count, 2)
        try await store.rotateInvite()
        XCTAssertEqual(saved?.code, changedInvite)
        XCTAssertNil(saved?.invitePending)
        try await store.rotateRecovery()
        XCTAssertEqual(saved?.recoveryCode, changedRecovery)
        try await store.removeMember(guestID)
        XCTAssertEqual(saved?.code, finalInvite)
        XCTAssertNil(saved?.invitePending)
        XCTAssertEqual(saved?.recoveryCode, changedRecovery)
        XCTAssertEqual(store.family?.members.map(\.id), [ownerID])
        XCTAssertEqual(store.entries.first?.author, "已退出成员")
        XCTAssertTrue(store.hasLoadedEntries)
    }

    func testEntryMutationUsesServerRevisionAndRejectsConflicts() async throws {
        var call = 0
        let store = Store(load: owner, save: { _ in XCTFail() }) { request in
            call += 1
            let version = request.value(forHTTPHeaderField: "If-Match")
            switch call {
            case 1:
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(version)
                return try self.response(request, self.workspace([self.record()]))
            case 2:
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(version, "\"1\"")
                return try self.response(request, self.workspace([self.record(revision: 2)]))
            case 3:
                XCTAssertEqual(version, "\"1\"")
                return try self.response(request, ["error": "冲突"], status: 409)
            default:
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(version, "\"2\"")
                XCTAssertNil(request.httpBody)
                return try self.response(request, self.workspace([]))
            }
        }
        let item = Entry(id: "48f6eaa2-31c0-4f5a-8299-5734e433fbf4", amount: 1230, kind: "expense",
                         category: "餐饮", date: "2024-02-29", note: "早餐", author: nil, bookId: bookID)
        try await store.change(item, method: "POST")
        let original = try XCTUnwrap(store.entries.first)
        try await store.change(original, method: "PUT")
        await store.run { try await store.change(original, method: "PUT") }
        XCTAssertTrue(store.error?.contains("刷新") == true)
        XCTAssertEqual(store.entries.first?.revision, 2)
        try await store.change(XCTUnwrap(store.entries.first), method: "DELETE")
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(call, 4)
    }

    func testInvalidRefreshCannotReplaceLastSnapshot() async throws {
        var payload = [record()]
        let store = Store(load: owner, save: { _ in XCTFail() }) { request in
            try self.response(request, self.workspace(payload))
        }
        await store.refresh()
        let original = try XCTUnwrap(store.entries.first)
        let invalid: [[String: Any]] = [
            ["date": "2025-02-29"], ["date": "2024-2-29"], ["amount": 0], ["amount": 1_000_000_000_000],
            ["revision": 0], ["id": "bad"], ["kind": "unknown"], ["category": ""],
            ["note": String(repeating: "🍎", count: 501)]
        ]
        for replacement in invalid {
            store.error = nil
            payload = [record().merging(replacement) { _, new in new }]
            await store.refresh()
            XCTAssertNotNil(store.error)
            XCTAssertEqual(store.entries, [original])
        }
        store.error = nil
        payload = [record(), record()]
        await store.refresh()
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.entries, [original])
        XCTAssertTrue(store.hasLoadedEntries)
    }

    func testRevokedSessionClearsFamilyAndEntriesWhileForbiddenKeepsLogin() async throws {
        var status = 200
        var deletions = 0
        let store = Store(load: owner, save: { if $0 == nil { deletions += 1 } }) { request in
            if status != 200 { return try self.response(request, ["error": "拒绝"], status: status) }
            if request.url?.path == "/api/family" { return try self.response(request, self.family()) }
            return try self.response(request, self.workspace([self.record()]))
        }
        try await store.loadFamily()
        await store.refresh()
        status = 403
        await store.refresh()
        XCTAssertNotNil(store.session)
        XCTAssertEqual(deletions, 0)
        status = 401
        await store.refresh()
        XCTAssertEqual(deletions, 1)
        XCTAssertNil(store.session)
        XCTAssertNil(store.family)
        XCTAssertFalse(store.hasLoadedEntries)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testLateRefreshAfterLogoutIsIgnored() async {
        var duringRequest = {}
        let store = Store(load: owner, save: { _ in }) { request in
            duringRequest()
            return try self.response(request, self.workspace([self.record()]))
        }
        duringRequest = { [weak store] in store?.leave() }
        await store.refresh()
        XCTAssertNil(store.session)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.hasLoadedEntries)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(store.busy)
    }

    func testTimeoutDoesNotReplayMutation() async throws {
        var calls = 0
        var data = try JSONEncoder().encode(owner())
        let store = Store(load: owner, save: { data = try JSONEncoder().encode($0) }) { _ in
            calls += 1
            XCTAssertEqual(try JSONDecoder().decode(Session.self, from: data).invitePending, true)
            throw URLError(.timedOut)
        }
        await store.run { try await store.rotateInvite() }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.session?.code, invite)
        XCTAssertEqual(store.session?.invitePending, true)
        XCTAssertTrue(store.error?.contains("更新邀请码") == true)
        XCTAssertFalse(store.busy)

        let newInvite = "AABBCCDD" + String(repeating: "3", count: 12)
        let restarted = Store(load: { try JSONDecoder().decode(Session.self, from: data) },
                              save: { data = try JSONEncoder().encode($0) }) { request in
            try self.response(request, ["code": newInvite])
        }
        XCTAssertEqual(restarted.session?.invitePending, true)
        try await restarted.rotateInvite()
        XCTAssertNil(restarted.session?.invitePending)
        XCTAssertEqual(try JSONDecoder().decode(Session.self, from: data).code, newInvite)
    }

    func testRecoveryTimeoutNeverRestoresOldCodeAfterRelaunch() async throws {
        var calls = 0
        var saved: Session? = try owner()
        let store = Store(load: { saved }, save: { saved = $0 }) { _ in
            calls += 1
            XCTAssertNotNil(saved)
            XCTAssertNil(saved?.recoveryCode)
            throw URLError(.timedOut)
        }
        await store.run { try await store.rotateRecovery() }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(store.session?.recoveryCode)
        XCTAssertTrue(store.error?.contains("重新生成恢复码") == true)
        let newRecovery = "AABBCCDD" + String(repeating: "5", count: 24)
        let restarted = Store(load: { saved }, save: { saved = $0 }) { request in
            try self.response(request, ["recoveryCode": newRecovery])
        }
        XCTAssertNotNil(restarted.session)
        XCTAssertNil(restarted.session?.recoveryCode)
        try await restarted.rotateRecovery()
        XCTAssertEqual(saved?.recoveryCode, newRecovery)
    }

    func testPreflightKeychainFailurePreventsAllRotationRequests() async throws {
        var calls = 0
        var saves = 0
        let store = Store(load: owner, save: { _ in
            saves += 1
            throw Failure("不可写")
        }) { request in
            calls += 1
            XCTAssertEqual(request.url?.path, "/api/family")
            return try self.response(request, self.family())
        }
        try await store.loadFamily()
        await store.run { try await store.rotateRecovery() }
        await store.run { try await store.rotateInvite() }
        await store.run { try await store.removeMember(guestID) }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(saves, 3)
        XCTAssertEqual(store.session, try owner())
        XCTAssertTrue(store.error?.contains("尚未提交") == true)
    }

    func testInvalidRemovalResponseLeavesInviteHidden() async throws {
        var saved: Session?
        let store = Store(load: owner, save: { saved = $0 }) { request in
            if request.url?.path == "/api/family" { return try self.response(request, self.family()) }
            return try self.response(request, ["code": self.invite])
        }
        try await store.loadFamily()
        await store.run { try await store.removeMember(guestID) }
        XCTAssertEqual(store.session?.invitePending, true)
        XCTAssertEqual(saved?.invitePending, true)
        XCTAssertEqual(saved?.recoveryCode, recovery)
        XCTAssertTrue(store.error?.contains("刷新成员列表") == true)
    }

    func testFailedFinalKeychainWriteKeepsOnlyVerifiedNewRecoveryCodeInMemory() async throws {
        var saved: Session? = try owner()
        let newRecovery = "AABBCCDD" + String(repeating: "5", count: 24)
        let store = Store(load: owner, save: { next in
            if next?.recoveryCode != nil { throw Failure("写入失败") }
            saved = next
        }) { request in
            try self.response(request, ["recoveryCode": newRecovery])
        }
        await store.run { try await store.rotateRecovery() }
        XCTAssertNil(saved?.recoveryCode)
        XCTAssertEqual(store.session?.recoveryCode, newRecovery)
        XCTAssertTrue(store.error?.contains("备份") == true)
    }

    func testRevocationDuringRotationStillClearsKeychain() async throws {
        var saved: Session? = try owner()
        let store = Store(load: owner, save: { saved = $0 }) { request in
            try self.response(request, ["error": "登录失效"], status: 401)
        }
        await store.run { try await store.rotateRecovery() }
        XCTAssertNil(saved)
        XCTAssertNil(store.session)
        XCTAssertTrue(store.error?.contains("登录已失效") == true)
    }

    func testKeychainFailureKeepsNewRecoveryCodeAvailable() async {
        let store = Store(load: { nil }, save: { _ in throw Failure("无法写入") }) { request in
            try self.response(request, self.authentication())
        }
        await store.run { try await store.enter(address, "爸爸", nil) }
        XCTAssertEqual(store.session?.recoveryCode, recovery)
        XCTAssertTrue(store.error?.contains("备份") == true)
    }

    func testAccountDeletionConflictPreservesLoginUntilConfirmed() async throws {
        var conflict = true
        var deletions = 0
        let store = Store(load: owner, save: { if $0 == nil { deletions += 1 } }) { request in
            XCTAssertEqual(request.url?.path, "/api/me")
            XCTAssertEqual(request.httpMethod, "DELETE")
            if conflict { return try self.response(request, ["error": "仍有成员"], status: 409) }
            return try self.response(request, [String: String]())
        }
        await store.run { try await store.deleteAccount() }
        XCTAssertNotNil(store.session)
        XCTAssertEqual(deletions, 0)
        conflict = false
        try await store.deleteAccount()
        XCTAssertNil(store.session)
        XCTAssertEqual(deletions, 1)
    }
}
