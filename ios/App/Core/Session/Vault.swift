import Foundation
import Security

// 沿用历史钥匙串标识，升级和空间切换都使用同一份设备会话。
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
