import Foundation

// 远程凭据的内存状态与钥匙串写入策略。选择本机空间时暂停使用，不清空凭据。
struct SessionStore {
    private let save: (Session?) throws -> Void
    private(set) var current: Session?
    private(set) var needsSave = false
    private(set) var restoreIssue: String?

    init(load: () throws -> Session?, save: @escaping (Session?) throws -> Void) {
        self.save = save
        do {
            let stored = try load()
            guard stored?.valid != false else { throw Failure("登录信息已损坏，请重新加入或恢复家庭") }
            current = stored
        } catch {
            // 解锁前读取失败不能当作用户已退出，留到用户打开云端入口时提示。
            restoreIssue = (error as? Failure)?.message ?? "登录信息无法读取，请重新加入或恢复家庭"
        }
    }

    // 服务端已提交时保留最新凭据，失败只能重试本机保存，不能重放云端操作。
    mutating func accept(_ next: Session) throws {
        guard next.valid else { throw Failure.invalidResponse }
        restoreIssue = nil
        current = next
        try persist(next)
    }

    mutating func persist(_ expected: Session) throws {
        guard expected == current, expected.valid else { throw Failure.invalidResponse }
        do {
            try save(expected)
            needsSave = false
        } catch {
            needsSave = true
            throw Failure("本机凭据保存失败，请解锁设备后重试")
        }
    }

    // 换码前必须先持久化失效标志，失败保留原码并中止远端请求。
    mutating func prepareRotation(_ pending: Session) throws {
        try Task.checkCancellation()
        do {
            try save(pending)
        } catch {
            throw Failure("无法写入钥匙串，尚未提交操作。请解锁设备后重试")
        }
        current = pending
        needsSave = false
    }

    mutating func clear(revoked: Bool) throws {
        if revoked { discard() }
        try save(nil)
        discard()
    }

    mutating func discard() {
        current = nil
        needsSave = false
    }
}
