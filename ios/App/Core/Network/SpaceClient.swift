import Foundation

// 不跟随跳转，避免把登录凭据、邀请码或恢复码提交到另一个站点。
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// 只负责当前空间的传输。身份撤销和业务提示由应用收到响应后处理。
struct SpaceClient {
    struct Rejection: Error {
        let status: Int
    }

    let transport: Transport

    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    private static let client: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await client.data(for: request)
    }

    @MainActor
    func data(_ path: String, _ method: String, _ body: Data?, session: Session?, loginBase: URL?,
              revision: Int?, version: String?, contentType: String, responseType: String, access: UUID? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard let base = loginBase ?? session?.base, loginBase == nil || session == nil else {
            throw Failure("登录状态已变化，请重试")
        }
        let prefix = session?.link.map { "spaces/" + $0.id + "/" } ?? ""
        let url = base.appendingPathComponent(prefix + path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let token = session?.token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let access { request.setValue(access.uuidString.lowercased(), forHTTPHeaderField: "X-Access-Version") }
        if let version { request.setValue(version, forHTTPHeaderField: "X-Workspace-Version") }
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled else { throw CancellationError() }
            var failure = Self.unavailable(method)
            failure.interrupted = true
            throw failure
        }

        if method == "GET" { try Task.checkCancellation() }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.invalidResponse }
        guard http.statusCode == 200 else { throw Rejection(status: http.statusCode) }
        guard http.mimeType == responseType else { throw Failure.invalidResponse }
        return data
    }

    static func unavailable(_ method: String) -> Failure {
        if method == "GET" { return Failure("无法读取数据，请检查网络和服务器地址后刷新") }
        return Failure("未能确认操作结果，请检查网络并刷新核对，避免重复提交")
    }
}
