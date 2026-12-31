import Foundation

struct Failure: LocalizedError {
    let message: String
    var status: Int?
    var interrupted = false

    // 无法判定服务端是否已提交时，只允许查账，不自动重放。
    var uncertainWrite: Bool { status == nil || status == 408 || (status ?? 0) >= 500 }

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }

    static let invalidResponse = Failure("服务器返回的数据不完整，请检查地址或刷新重试")
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    func isFamilyCode(length: Int) -> Bool {
        utf8.count == length && utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    // 与服务端按 Unicode 码点计数保持一致，避免组合字符绕过上限。
    var validName: Bool {
        !trimmed.isEmpty && unicodeScalars.count <= 32
    }
}
