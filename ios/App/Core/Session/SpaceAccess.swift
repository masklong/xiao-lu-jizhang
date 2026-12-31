import Foundation

// 服务端按同一依赖校验每一次业务操作，界面从当前空间身份决定可用入口。
enum Capability: String, Codable, CaseIterable, Identifiable {
    case members, read, write, assets, budget, export, `import`, todos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .members: "管理普通成员"
        case .read: "查看账目与预算"
        case .write: "记账和管理账本"
        case .assets: "查看资产"
        case .budget: "管理预算"
        case .export: "导出 Excel"
        case .import: "导入 Excel 与本机账本"
        case .todos: "生活待办"
        }
    }

    var dependencies: Set<Self> {
        switch self {
        case .members, .read, .todos: []
        case .assets, .write, .budget: [.read]
        case .export: [.read, .assets]
        case .import: [.read, .write, .assets, .budget]
        }
    }

    func toggled(_ on: Bool, in set: Set<Self>) -> Set<Self> {
        if on { return set.union(dependencies).union([self]) }
        return set.filter { $0 != self && !$0.dependencies.contains(self) }
    }
}

enum FamilyRole: String, Codable {
    case member, admin, owner

    var title: String {
        switch self {
        case .member: "成员"
        case .admin: "管理员"
        case .owner: "创建者"
        }
    }
}

struct SpaceAccess: Decodable, Equatable {
    let id: String
    let role: FamilyRole
    let permissions: Set<Capability>
    let version: UUID
    let accountId: UUID?

    var valid: Bool {
        UUID(uuidString: id) != nil && permissions.allSatisfy { $0.dependencies.isSubset(of: permissions) }
    }
}

struct FamilyProfile: Decodable, Equatable {
    static let avatars = ["house.fill", "heart.fill", "leaf.fill", "pawprint.fill", "sun.max.fill", "moon.stars.fill"]
    let title, avatar: String
    let revision: UUID
    let successor: String?
    let invitation: Set<Capability>
    let inviteVersion, recoveryVersion: UUID?
}

struct AuthorizationInfo: Decodable, Equatable {
    let admin, linked: Bool
    let permissions: Set<Capability>
}

struct SignedInDevice: Decodable, Identifiable {
    let id: UUID
    let device: String
    let current: Bool
    let created, expires: Int
}
