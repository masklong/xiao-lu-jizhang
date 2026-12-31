import Foundation
import CryptoKit

// 只选择本账本引用的项目，不把整库备份、作者、照片或待办放入上传对象。
struct BookCopy: Encodable {
    let id = UUID().uuidString.lowercased()
    let member, version, access: String
    let profile: String?
    let book: LedgerBook
    let entries: [Entry]
    let budgets: [LedgerBudget]
    let accounts: [LedgerAccount]
    let catalog: [CatalogItem]

    var expected: CopyReceipt {
        var income = 0, expense = 0
        for item in entries {
            if item.expense { expense += item.amount }
            else { income += item.amount }
        }
        return CopyReceipt(id: id, bookId: book.id, member: member, entries: entries.count,
                           accounts: accounts.count, budgets: budgets.count, income: income, expense: expense)
    }
}

struct CopyReceipt: Codable, Equatable {
    let id, bookId, member: String
    let entries, accounts, budgets, income, expense: Int

    var valid: Bool {
        [id, bookId, member].allSatisfy { UUID(uuidString: $0) != nil }
            && [entries, accounts, budgets].allSatisfy { (0...20000).contains($0) }
            && (0...entries * Entry.maxAmount).contains(income) && (0...entries * Entry.maxAmount).contains(expense)
    }
}

struct CopyPreview {
    let visit: UUID
    let sourceVersion: UUID
    let payload: BookCopy
    let target: String
    let accountMapping, categories, conflicts: [String]
    let movements, plans, linked: Int
    let data: Data

    // 同名只生成明确的新名称，用户逐项核对后才创建，不覆盖任何云端记录。
    private static func unique(_ value: String, used: inout Set<String>) -> String {
        if used.insert(value).inserted { return value }
        var index = 1
        while true {
            let suffix = " 副本" + (index == 1 ? "" : String(index))
            let prefix = String(value.unicodeScalars.prefix(32 - suffix.unicodeScalars.count))
            if used.insert(prefix + suffix).inserted { return prefix + suffix }
            index += 1
        }
    }

    @concurrent static func make(source: WorkspaceSnapshot, bookID: String, cloud: WorkspaceSnapshot,
                                info: FamilyInfo, visit: UUID) async throws -> Self {
        let local = source.value, remote = cloud.value
        guard let access = info.access, access.permissions.contains(.import),
              let version = cloud.version, let original = source.version,
              var book = local.books.first(where: { $0.id == bookID }) else { throw Failure.invalidResponse }
        guard !remote.books.contains(where: { $0.id.lowercased() == bookID.lowercased() }) else {
            throw Failure("目标已包含同编号账本，无法重复复制。请核对目标账本。")
        }
        var names = Set(remote.books.map(\.name))
        var conflicts = [String]()
        let name = unique(book.name, used: &names)
        if name != book.name { conflicts.append("同名账本将另存为「" + name + "」。") }
        book.name = name
        book.primary = false
        book.archived = false
        var entries = local.entries.filter { $0.bookId == bookID }.map(\.snapshotValue)
        let budgets = local.budgets.filter { $0.bookId == bookID }
        let references = entries.compactMap(\.accountId).reduce(into: [String: Int]()) { counts, id in
            counts[id, default: 0] += 1
        }
        var accountNames = Set(remote.accounts.map(\.name))
        var accounts = [LedgerAccount](), mapping = [String: String](), labels = [String]()
        var categories = Set<CatalogItem>()
        for item in local.accounts where references[item.id] != nil {
            let target = unique(item.name, used: &accountNames)
            if target != item.name { conflicts.append("同名账户将另存为「" + target + "」。") }
            let account = LedgerAccount(name: target, kind: item.kind, opening: 0, included: item.included)
            accounts.append(account)
            mapping[item.id] = account.id
            let sourceName = item.name + (item.archived ? "（已归档）" : "")
            labels.append(sourceName + " → " + target + " · \(references[item.id, default: 0]) 笔")
            if item.kind.hasPrefix("custom:") {
                categories.insert(CatalogItem(scope: "account", path: String(item.kind.dropFirst(7))))
            }
        }
        guard entries.count + budgets.count + accounts.count <= 20000 else { throw Failure("单次复制最多两万行。") }
        for i in entries.indices {
            if let account = entries[i].accountId {
                guard let new = mapping[account] else { throw LocalIssue.damaged }
                entries[i].accountId = new
            }
            for part in entries[i].parts {
                categories.insert(CatalogItem(scope: entries[i].kind, path: part.category))
            }
        }
        for budget in budgets where !budget.category.isEmpty {
            categories.insert(CatalogItem(scope: "expense", path: budget.category))
        }
        for item in Array(categories) where item.parts.count == 2 {
            categories.insert(CatalogItem(scope: item.scope, path: item.parts[0]))
        }
        let existing = Set(remote.catalog ?? [])
        let missing = (local.catalog ?? []).filter { categories.contains($0) && !existing.contains($0) }
            .sorted { $0.parts.count < $1.parts.count }
        let existingEntries = Set(remote.entries.map { $0.id.lowercased() })
        let existingBudgets = Set(remote.budgets.map { $0.id.lowercased() })
        guard !entries.contains(where: { existingEntries.contains($0.id.lowercased()) }),
              !budgets.contains(where: { existingBudgets.contains($0.id.lowercased()) }) else {
            throw Failure("目标中已有相同编号的流水或预算，无法合并。")
        }
        let payload = BookCopy(member: access.id, version: version.uuidString.lowercased(),
                               access: access.version.uuidString.lowercased(),
                               profile: info.profile?.revision.uuidString.lowercased(), book: book,
                               entries: entries, budgets: budgets, accounts: accounts, catalog: missing)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(payload)
        guard data.count <= 8 * 1024 * 1024, entries.count + budgets.count + accounts.count + missing.count <= 20000
        else { throw Failure("副本超过单次 8 MiB 或两万行的上限，未上传。") }
        let ids = Set(entries.map(\.id))
        let related = local.todos?.results.filter { $0.entryId.map(ids.contains) == true }.count ?? 0
        let additions = Set(missing)
        let descriptions = categories.map { item in
            let kind = item.scope == "expense" ? "支出" : "收入"
            let label = item.scope == "account" ? "账户类型" : kind
            return label + " · " + item.path + (additions.contains(item) ? "（新增）" : "（沿用）")
        }.sorted()
        return Self(visit: visit, sourceVersion: original, payload: payload,
                    target: info.profile?.title ?? info.name + "的个人空间", accountMapping: labels,
                    categories: descriptions, conflicts: conflicts, movements: local.movements.count,
                    plans: local.todos?.plans.count ?? 0, linked: related, data: data)
    }
}

// 本地受保护目录只保存待回查凭据，不缓存可重放的请求。站点和目标成员共同定位。
extension LocalLedgerRepository {
    func copyMarker(site: URL, member: String) -> URL {
        let key = SHA256.hash(data: Data((site.absoluteString + "/" + member).utf8))
        let file = key.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("copy-" + file)
    }

    func pendingCopy(site: URL, member: String) throws -> CopyReceipt? {
        let file = copyMarker(site: site, member: member)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let receipt = try JSONDecoder().decode(CopyReceipt.self, from: Data(contentsOf: file))
        guard receipt.member == member, receipt.valid else { throw LocalIssue("复制凭据损坏，请先核对云端账本。") }
        return receipt
    }

    func beginCopy(_ receipt: CopyReceipt, site: URL) throws {
        guard try pendingCopy(site: site, member: receipt.member) == nil else { throw Failure("请先核对上次复制结果。") }
        let url = copyMarker(site: site, member: receipt.member)
        try JSONEncoder().encode(receipt).write(to: url, options: [.atomic, .completeFileProtection])
    }

    func clearCopy(_ receipt: CopyReceipt, site: URL) throws {
        guard try pendingCopy(site: site, member: receipt.member) == receipt else { return }
        try FileManager.default.removeItem(at: copyMarker(site: site, member: receipt.member))
    }
}

extension Store {
    func sourceForCopy() async throws -> WorkspaceSnapshot {
        guard spaces.hasLocal, !isLocal, allows(.import), family?.access != nil else {
            throw Failure("请先选择允许导入的云端空间。")
        }
        let original = visit
        let source = try await spaces.localAccess().execute(.read, previous: nil) { _ in }
        guard original == visit else { throw CancellationError() }
        return source
    }

    func previewCopy(_ book: String) async throws -> CopyPreview {
        try await loadFamily()
        let original = visit
        try await syncWorkspace()
        let local = try await sourceForCopy()
        guard original == visit, let snapshot, let family else { throw CancellationError() }
        let preview = try await CopyPreview.make(source: local, bookID: book, cloud: snapshot, info: family, visit: original.id)
        guard original == visit else { throw CancellationError() }
        return preview
    }

    func pendingCopy() async throws -> CopyReceipt? {
        guard let site = session?.base, let access = family?.access, allows(.import) else { throw Failure.invalidResponse }
        return try await spaces.localAccess().pendingCopy(site: site, member: access.id)
    }

    func checkCopy(_ expected: CopyReceipt) async throws -> CopyReceipt? {
        guard let site = session?.base, expected.member == family?.access?.id,
              try await pendingCopy() == expected else { throw Failure.invalidResponse }
        let result: CopyReceipt
        do {
            result = try await request("copies/" + expected.id, "GET")
        } catch let failure as Failure where failure.status == 404 {
            // 查询时尚未提交也可能仍在服务端排队。下一次确认仍受源账本唯一约束保护。
            try await spaces.localAccess().clearCopy(expected, site: site)
            return nil
        }
        guard result == expected else { throw Failure.invalidResponse }
        try await spaces.localAccess().clearCopy(expected, site: site)
        return result
    }

    func confirmCopy(_ preview: CopyPreview) async throws -> CopyReceipt {
        let source = try await sourceForCopy()
        let expected = preview.payload.expected
        guard let site = session?.base, visit.id == preview.visit, preview.sourceVersion == source.version,
              preview.payload.version == snapshot?.version?.uuidString.lowercased(),
              preview.payload.access == family?.access?.version.uuidString.lowercased(),
              preview.payload.profile == family?.profile?.revision.uuidString.lowercased(),
              expected.member == family?.access?.id else { throw Failure("来源或目标已变化，请重新预览。") }
        let local = try spaces.localAccess()
        try await local.beginCopy(expected, site: site)
        guard visit.id == preview.visit else { throw CancellationError() }
        do {
            let result: CopyReceipt = try await request("copies", "POST", preview.data)
            guard result == expected else { throw Failure.invalidResponse }
            try await local.clearCopy(expected, site: site)
            return result
        } catch let failure as Failure {
            if !failure.uncertainWrite {
                try await local.clearCopy(expected, site: site)
            } else if visit.id == preview.visit, let confirmed = try await checkCopy(expected) {
                return confirmed
            }
            throw failure
        }
    }
}
