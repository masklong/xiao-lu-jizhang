import CommonCrypto
import CryptoKit
import Foundation

// 第一版固定口令派生参数，避免外部文件任意放大计算量。头部和盐也参与认证。
enum LocalBackup {
    static let limit = 64 * 1024 * 1024
    private static let header = Data("XIAOLU-1".utf8)
    private static let saltLength = 16
    private static let invalid = LocalIssue("口令不正确或备份已损坏，原账本未更改。")

    private static func key(password: String, salt: Data) throws -> SymmetricKey {
        let bytes = password.precomposedStringWithCanonicalMapping.utf8CString
        var key = [UInt8](repeating: 0, count: 32)
        let result = bytes.withUnsafeBufferPointer { input in
            salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), input.baseAddress, bytes.count - 1,
                                      raw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &key, 32)
            }
        }
        guard result == kCCSuccess else { throw LocalIssue("无法处理备份口令，请稍后重试。") }
        return SymmetricKey(data: key)
    }

    static func seal(_ records: LocalRecords, password: String) throws -> Data {
        guard password.trimmed.count >= 8 else { throw LocalIssue("请设置至少 8 个字符的备份口令。") }
        var salt = Data(count: saltLength)
        let status = salt.withUnsafeMutableBytes { bytes in
            guard let address = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, saltLength, address)
        }
        guard status == errSecSuccess else { throw LocalIssue("暂时无法加密备份，请重试。") }
        let prefix = header + salt
        let payload = try PropertyListEncoder().encode(records)
        let secret = try key(password: password, salt: salt)
        guard let sealed = try AES.GCM.seal(payload, using: secret, authenticating: prefix).combined,
              sealed.count + prefix.count <= limit else { throw LocalIssue("备份超过 64 MB，未导出。") }
        return prefix + sealed
    }

    static func open(_ file: Data, password: String) throws -> LocalRecords {
        let offset = header.count + saltLength
        guard file.starts(with: header) else { throw LocalIssue("请选择受支持的小鹿本机备份。") }
        guard file.count > offset + 28, file.count <= limit else { throw invalid }
        let salt = file.dropFirst(header.count).prefix(saltLength)
        let secret = try key(password: password, salt: salt)
        do {
            let box = try AES.GCM.SealedBox(combined: file.dropFirst(offset))
            let payload = try AES.GCM.open(box, using: secret, authenticating: file.prefix(offset))
            return try PropertyListDecoder().decode(LocalRecords.self, from: payload)
        } catch {
            throw invalid
        }
    }
}

extension LocalLedgerRepository {
    // 仅在本机串行域内取得一致数据、加密和重建，文件选择器只接触密文。
    func backup(password: String) throws -> Data {
        do {
            return try LocalBackup.seal(records(), password: password)
        } catch let issue as LocalIssue {
            throw issue
        } catch {
            throw LocalIssue("无法导出，请检查本机账本和剩余空间。")
        }
    }

    func restore(_ data: Data, password: String) throws {
        do {
            let records = try LocalBackup.open(data, password: password)
            try Task.checkCancellation()
            try install(records)
        } catch let issue as LocalIssue {
            throw issue
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LocalIssue("恢复失败，请核对备份和剩余空间。原账本未更改。")
        }
    }
}
