import Foundation
import UIKit

// 本机和个人空间沿用原有能力。旧版家庭仅在成功核对成员、确认旧协议后开放。
extension Store {
    func allows(_ capability: Capability) -> Bool {
        if isLocal || session?.personal == true { return capability != .members }
        guard let family else { return false }
        if let access = family.access { return access.permissions.contains(capability) }
        return capability != .members || family.owner
    }

    func canEdit(_ entry: Entry) -> Bool { allows(.write) && entry.locked != true }

    var canPay: Bool { allows(.todos) && allows(.write) && allows(.assets) }
    var canEditProfile: Bool { family?.owner == true || family?.access?.role == .admin }

    func canRemove(_ member: Member) -> Bool {
        guard !member.current, !member.owner, allows(.members) else { return false }
        if family?.owner == true { return true }
        guard let grant = family?.authorizations?[member.id] else { return false }
        return !grant.admin && !grant.permissions.contains(.members)
    }

    // 只发送机型和安装内随机尾号，不读取用户给设备起的名字或广告标识。
    var deviceLabel: String {
        let defaults = UserDefaults.standard
        let key = "account.device.label"
        let label = defaults.string(forKey: key) ?? String(UUID().uuidString.prefix(5))
        defaults.set(label, forKey: key)
        return UIDevice.current.model + " · " + label
    }

    func signOut() async throws {
        if family?.access != nil {
            let result: [String: String] = try await request("session", "DELETE")
            guard result.isEmpty else { throw Failure.invalidResponse }
        }
        leave()
    }

    func devices() async throws -> [SignedInDevice] {
        struct List: Decodable { let devices: [SignedInDevice] }
        let result: List = try await request("account/devices", "GET")
        guard result.devices.filter(\.current).count == 1,
              Set(result.devices.map(\.id)).count == result.devices.count,
              result.devices.allSatisfy({ !$0.device.trimmed.isEmpty && $0.device.unicodeScalars.count <= 64
                  && $0.created > 0 && $0.expires > $0.created }) else { throw Failure.invalidResponse }
        return result.devices
    }

    func revoke(_ device: SignedInDevice) async throws {
        guard !device.current else { throw Failure("请使用退出此设备。") }
        _ = try await response("account/devices/" + device.id.uuidString.lowercased(), "DELETE")
    }

    func changeSecret(password: String, newPassword: String?) async throws -> String? {
        if let newPassword {
            let body = try JSONEncoder().encode(["password": password, "newPassword": newPassword])
            let result: [String: String] = try await request("account/password", "POST", body)
            guard result.isEmpty else { throw Failure.invalidResponse }
            return nil
        }
        struct Recovery: Decodable { let key: String }
        let result: Recovery = try await request("account/key", "POST", JSONEncoder().encode(["password": password]))
        guard result.key.isFamilyCode(length: 32) else { throw Failure.invalidResponse }
        return result.key
    }

    func recoverPassword(_ address: String, username: String, key: String, password: String) async throws {
        let body = try JSONEncoder().encode(["username": username.trimmed, "key": key.trimmed, "newPassword": password])
        let result: [String: String] = try await request("account/reset", "POST", body, loginBase: Session.apiBase(address))
        guard result.isEmpty else { throw Failure.invalidResponse }
    }

    // 资料和授权提交绑定用户编辑时的修订，拒绝用后续刷新结果替换确认条件。
    struct FamilyChange: Encodable {
        let revision: String
        var member: String?
        var title: String?
        var avatar: String?
        var role: FamilyRole?
        var permissions: Set<Capability>?

        init(_ profile: FamilyProfile, member: String? = nil) {
            revision = profile.revision.uuidString.lowercased()
            self.member = member
        }
    }

    func manageFamily(_ action: String, _ change: FamilyChange) async throws {
        let result: [String: String] = try await request("family/" + action, "POST", JSONEncoder().encode(change))
        guard result.isEmpty else { throw Failure.invalidResponse }
        try await loadFamily()
    }
}
