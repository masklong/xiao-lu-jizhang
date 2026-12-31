import Foundation
import Security

// 沿用历史钥匙串标识，升级和空间切换都使用同一份设备会话。
enum Vault {
    // UI 测试传入稳定 ID 以便冷启动；单测宿主也不能读取日常调试凭据。
    static let testScope: UUID? = {
        #if DEBUG && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["LEDGER_TEST_SESSION"] {
            return UUID(uuidString: value) ?? UUID()
        }
        if Bundle.main.object(forInfoDictionaryKey: "LedgerTesting") as? String == "YES" { return UUID() }
        #endif
        return nil
    }()

    private static var account: String {
        if let testScope { return "session." + testScope.uuidString }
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
