import Foundation
import UIKit

// 用户选择和云端凭据各自存续。默认偏好只记录空间选择和本机账本标识。
struct SpaceStore {
    private let preferences: UserDefaults
    let local: LocalLedgerRepository
    private let available: @MainActor () -> Bool
    private(set) var visitID = UUID()
    private(set) var isLocal: Bool
    private(set) var localBook: String?

    static var device: Self {
        var folder = URL.applicationSupportDirectory.appendingPathComponent("LocalLedger", isDirectory: true)
        var preferences = UserDefaults.standard
        #if DEBUG && targetEnvironment(simulator)
        if let id = Vault.testScope {
            folder = URL.applicationSupportDirectory.appendingPathComponent("Test-" + id.uuidString, isDirectory: true)
            preferences = UserDefaults(suiteName: "Test-" + id.uuidString) ?? preferences
        }
        #endif
        return Self(preferences: preferences, local: LocalLedgerRepository(directory: folder))
    }

    init(preferences: UserDefaults, local: LocalLedgerRepository,
         available: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }) {
        self.available = available
        self.preferences = preferences
        self.local = local
        isLocal = preferences.bool(forKey: "space.local")
        localBook = preferences.string(forKey: "space.local.book")
    }

    var hasLocal: Bool { preferences.bool(forKey: "space.local.created") }

    @MainActor func localAccess() throws -> LocalLedgerRepository {
        guard available() else { throw LocalIssue("本机账本受系统保护，请解锁设备后重试。") }
        return local
    }

    mutating func enter(local: Bool, remember: Bool) {
        visitID = UUID()
        isLocal = local
        guard remember else { return }
        if local { preferences.set(true, forKey: "space.local.created") }
        preferences.set(local, forKey: "space.local")
    }

    mutating func select(_ book: String?) {
        localBook = book
        preferences.set(book, forKey: "space.local.book")
    }
}

// 关掉本机页面不会删除本机库。云端登录只在明确选择云端时重新启用。
extension Store {
    var isLocal: Bool { spaces.isLocal }
    var hasSpace: Bool { isLocal || session != nil }
    var shared: Bool { session != nil && session?.personal != true }
    var selectedBookID: String? { isLocal ? spaces.localBook : session?.selectedBookID }
    var visibility: String {
        if isLocal { return "仅保存在本机" }
        return shared ? "家庭共享" : "仅自己可见"
    }

    var readTitle: String { isLocal ? "本机账本暂时无法读取" : "账本尚未同步" }

    var readGuidance: String {
        if isLocal { return "请解锁设备并检查可用空间。也可在右上角的本机设置中恢复备份。" }
        return "请检查网络和记账服务器，再试一次。"
    }

    var settingsTitle: String {
        if isLocal { return "本机设置" }
        return shared ? "我的家庭" : "个人设置"
    }

    var settingsSymbol: String {
        if isLocal { return "iphone" }
        return shared ? "person.2.fill" : "person.fill"
    }

    var reminderSpace: String? { isLocal ? "local" : session?.reminderSpace }

    func useLocal() async throws {
        guard !needsCredentialSave else { throw Failure("请先重试保存云端凭据，再切换空间。") }
        let original = visit
        do {
            let local = try spaces.localAccess()
            // 已创建的库即使损坏也能进入独立恢复页，不在切换时补建。
            if !spaces.hasLocal { try await local.prepare() }
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as LocalIssue {
            throw issue
        } catch {
            throw LocalIssue.unavailable
        }
        guard original == visit else { throw CancellationError() }
        switchSpace(local: true)
    }

    func useCloud() {
        switchSpace(local: false, remember: cloudSession != nil)
        error = credentialReadIssue
    }

    // 只有点开系统提醒才按其中的空间定位，不在目标空间尚未验证时处理期次。
    func followReminder(_ destination: String) async throws {
        if destination == "local" {
            guard spaces.hasLocal else { throw LocalIssue.damaged }
            try await useLocal()
            return
        }
        guard let cloudSession else { throw Failure("请先登录原账号，再查看待办。") }
        if isLocal { useCloud() }
        if destination == cloudSession.reminderSpace { return }
        if cloudSession.link != nil { try returnToPersonal() }
        if destination != "home" {
            try await loadFamily()
            guard let family = family?.links?.first(where: { $0.id == destination }) else {
                throw Failure("该家庭已不可用，请核对家庭列表。")
            }
            try switchFamily(family)
        }
    }
}
