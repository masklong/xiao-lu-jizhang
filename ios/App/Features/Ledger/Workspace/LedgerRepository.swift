import Foundation

// 业务命令不含网络路径。两种存储共用原始模型、版本和提交回执校验。
enum LedgerOperation {
    case read
    case resource(any WorkspaceResource, deleting: Bool)
    case catalog(scope: String, previous: String, path: String, artwork: CatalogArtwork?)
    case allocate(bookId: String, period: String, changes: [EntrySplit])
    case copy(id: String, bookId: String, source: String, period: String, amounts: [String: Int])
    case todo(TodoCommand, revision: Int)

    var reading: Bool {
        if case .read = self { return true }
        return false
    }
}

typealias LedgerVerification = (LedgerWorkspace) throws -> Void

protocol LedgerRepository {
    func execute(_ operation: LedgerOperation, previous: WorkspaceSnapshot?,
                 verify: LedgerVerification) async throws -> WorkspaceSnapshot
}

// 增量无法应用只补读一次。复制预算的批次身份不能用事后全量快照证明。
@MainActor
struct RemoteLedgerRepository: LedgerRepository {
    let send: (Request, String) async throws -> Data
    let isCurrent: () -> Bool

    func execute(_ operation: LedgerOperation, previous: WorkspaceSnapshot?,
                 verify: LedgerVerification) async throws -> WorkspaceSnapshot {
        func checkVisit() throws {
            guard isCurrent() else {
                throw CancellationError()
            }
            if operation.reading { try Task.checkCancellation() }
        }

        try checkVisit()
        let request = try Request(operation, previous: previous)
        let version = previous?.version?.uuidString.lowercased()
        let data = try await send(request, version ?? "full")
        var next = try? await WorkspaceSnapshot.decode(data, previous: previous)
        try checkVisit()
        if next == nil, version != nil {
            if case .copy = operation { throw SpaceClient.unavailable(request.method) }
            let full = try await send(Request(.read, previous: nil), "full")
            next = try? await WorkspaceSnapshot.decode(full, previous: nil)
            try checkVisit()
        }
        guard let next else { throw Failure.invalidResponse }
        try verify(next.value)
        return next
    }

    struct Request {
        var path = "workspace"
        var method = "POST"
        var body: Data?
        var revision: Int?

        @MainActor init(_ operation: LedgerOperation, previous: WorkspaceSnapshot?) throws {
            let encoder = JSONEncoder()
            switch operation {
            case .read:
                method = "GET"
            case let .resource(value, deleting):
                var resource = type(of: value).path
                // 取消拆分仍经专用接口，防止旧服务误写。
                if !deleting, let entry = value as? Entry,
                   entry.splits != nil || previous?.entriesByID[entry.id]?.splits != nil {
                    resource = "splits"
                }
                path += "/" + resource
                if value.revision > 0 {
                    path += "/" + value.id
                    revision = value.revision
                    method = "PUT"
                }
                if deleting { method = "DELETE" }
                else { body = try encoder.encode(value) }
            case let .catalog(scope, previous, name, artwork):
                path += "/catalog"
                encoder.outputFormatting = .withoutEscapingSlashes
                body = try encoder.encode(["scope": scope, "previous": previous, "path": name, "icon": artwork?.raw ?? ""])
            case let .allocate(book, period, changes):
                struct Allocation: Encodable {
                    let bookId, period: String
                    let changes: [EntrySplit]
                }

                path += "/budgets/allocate"
                let data = try encoder.encode(Allocation(bookId: book, period: period, changes: changes))
                guard data.count <= 16384 else { throw Failure("本次修改的分类过多，请分批保存") }
                body = data
            case let .copy(id, book, source, period, amounts):
                struct Copy: Encodable {
                    let id, bookId, sourcePeriod, period: String
                    var expectedAmounts: [String: Int]?
                    var expectedVersion: UUID?
                }

                path += "/budgets/copy"
                var copy = Copy(id: id, bookId: book, sourcePeriod: source, period: period, expectedAmounts: amounts)
                var data = try encoder.encode(copy)
                if data.count > 16384 {
                    guard let version = previous?.version else { throw Failure("分类过多，请升级记账服务后复制。") }
                    copy.expectedAmounts = nil
                    copy.expectedVersion = version
                    data = try encoder.encode(copy)
                }
                body = data
            case let .todo(command, original):
                path += "/todos"
                revision = original > 0 ? original : nil
                body = try encoder.encode(command)
            }
        }
    }
}
