import Foundation
import Combine
import Security

struct Entry: Codable, Identifiable {
    let id: String
    let amount: Int
    let kind, category, date, note: String
    let author: String?
    var expense: Bool { kind == "expense" }
}

struct Session: Codable {
    let base: URL
    let token, code: String
}

enum Vault {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "FamilyLedger",
         kSecAttrAccount as String: "session"]
    }

    static func load() -> Session? {
        var options = query
        options[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(options as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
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

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var session = Vault.load()
    @Published var entries: [Entry] = []
    @Published var busy = false
    @Published var error: String?
    private let client = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    private func request(_ url: URL, _ method: String, _ body: Data? = nil, token: String? = nil) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await client.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200...299: return data
        case 401, 403: throw Failure(token == nil ? "请检查邀请码" : "登录失效，请退出后重新加入家庭")
        case 404: throw Failure("未找到记录或家庭，请检查地址、邀请码或刷新账本")
        case 429: throw Failure("操作频繁，请稍后再试")
        case 400, 422: throw Failure("请检查填写内容和长度")
        default: throw Failure("服务器请求失败，请刷新后再试")
        }
    }

    func run(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { try await action() }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }

    func enter(_ address: String, _ name: String, _ code: String?) async throws {
        guard let url = URL(string: address.trimmed), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw Failure("请输入完整的 HTTPS 地址") }
        let base = url.lastPathComponent == "api" ? url : url.appendingPathComponent("api")
        var fields = ["name": name.trimmed]
        fields["code"] = code?.trimmed
        let data = try await request(base.appendingPathComponent(code == nil ? "create" : "join"),
                                     "POST", JSONEncoder().encode(fields))
        struct Auth: Decodable { let token, code: String }
        let auth = try JSONDecoder().decode(Auth.self, from: data)
        let next = Session(base: base, token: auth.token, code: auth.code)
        try Vault.save(next)
        session = next
    }

    func leave() {
        do {
            try Vault.save(nil)
            entries = []
            session = nil
        } catch { self.error = error.localizedDescription }
    }

    func refresh() async {
        await run {
            guard let session else { return }
            let data = try await request(session.base.appendingPathComponent("entries"), "GET", token: session.token)
            entries = try JSONDecoder().decode([Entry].self, from: data)
        }
    }

    func change(_ item: Entry, method: String) async throws {
        guard let session else { throw Failure("请重新登录") }
        var url = session.base.appendingPathComponent("entries")
        if method != "POST" { url.appendPathComponent(item.id) }
        let body = method == "DELETE" ? nil : try JSONEncoder().encode(item)
        let data = try await request(url, method, body, token: session.token)
        if method == "DELETE" {
            entries.removeAll { $0.id == item.id }
        } else {
            let saved = try JSONDecoder().decode(Entry.self, from: data)
            entries.removeAll { $0.id == saved.id }
            entries.insert(saved, at: 0)
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
