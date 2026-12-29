import Foundation

// 不跟随跳转，避免把建家密钥、邀请码或恢复码提交到另一个站点。
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum LedgerHTTP {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    private static let client: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await client.data(for: request)
    }

    // 只展示本地业务错误，不直接回显外部服务的错误正文。
    static func failure(_ status: Int, path: String, method: String) -> Failure {
        switch status {
        case 401, 403:
            switch path {
            case "create": return Failure("请检查建家密钥")
            case "join": return Failure("邀请码无效或已更新，请向创建人索取新码")
            case "recover": return Failure("恢复码无效或已更新，请检查后重试")
            default: return Failure("当前成员没有此操作权限")
            }
        case 404:
            if path == "workspace" { return Failure("服务端尚未支持多账本，请先升级记账服务") }
            if path == "workspace/budgets/copy" { return Failure("上一期没有可复制的预算，请刷新后核对") }
            return Failure("未找到记录或成员，请刷新后重试；也请核对服务器地址")
        case 409, 428:
            if path == "me" { return Failure("请先移除其他成员，再注销并删除家庭账本") }
            if path == "workspace/books" || path == "workspace/accounts" {
                return Failure("名称已使用或记录已存在，请刷新后核对")
            }
            if path.hasPrefix("workspace/budgets") { return Failure("该期预算已存在或被修改，请刷新后核对") }
            if path == "workspace/movements" { return Failure("账户余额已变动或记录已存在，请刷新后重新核对") }
            if path == "workspace/entries" { return Failure("这笔记录已存在，请先刷新账本核对") }
            return Failure("记录已被家人修改，请关闭编辑页并刷新后重试")
        case 412:
            return Failure("账本已有变化，本次未删除。请重新查看注销范围。")
        case 429:
            return Failure("操作频繁，请稍后再试")
        case 422:
            if method == "DELETE" { return Failure("仍有关联记录，无法删除，请保留或归档") }
            return Failure("请检查账本和账户是否已归档，刷新后再试")
        case 400, 413:
            return Failure("请检查填写内容和长度")
        default:
            return unavailable(method)
        }
    }

    static func unavailable(_ method: String) -> Failure {
        if method == "GET" { return Failure("无法读取数据，请检查网络和服务器地址后刷新") }
        return Failure("未能确认操作结果，请检查网络并刷新核对，避免重复提交")
    }
}
