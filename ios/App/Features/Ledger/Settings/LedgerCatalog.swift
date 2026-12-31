import Foundation

// 支出按完整路径保存。一级汇总包含原一级流水与所有直属子项，避免同名二级串账。
struct ExpensePath {
    let root: String
    let child: String?

    init(_ path: String) {
        let parts = path.components(separatedBy: CatalogItem.separator)
        if parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) {
            root = parts[0]
            child = parts[1]
        } else {
            root = path
            child = nil
        }
    }

    static func matches(_ path: String, category: String, expense: Bool, exact: Bool) -> Bool {
        path == category || (expense && !exact && ExpensePath(path).root == category)
    }
}

// 分类以完整路径存入流水和预算，同名二级分类在不同父项下独立统计。
struct CatalogItem: Codable, Hashable {
    static let separator = " / "
    let scope: String
    let path: String

    var parts: [String] { path.components(separatedBy: Self.separator) }

    static func defaults(_ scope: String) -> [String] {
        switch scope {
        case "account": return LedgerAccount.kinds.map { AssetKind.appearance($0).title }
        case "income": return LedgerCategory.income
        case "expense": return LedgerCategory.expenses
        default: return []
        }
    }

    func valid(in items: Set<Self>) -> Bool {
        let names = parts
        let builtIn = Self.defaults(scope)
        guard path.validName, !builtIn.isEmpty, !builtIn.contains(path), names.count <= 2,
              names.allSatisfy({ $0.validName && $0.trimmed == $0 && !$0.contains("/") }) else { return false }
        if names.count == 1 { return true }
        return scope == "expense" && (builtIn.contains(names[0]) || items.contains(Self(scope: scope, path: names[0])))
    }
}

extension LedgerWorkspace {
    func children(of root: String) -> [String] {
        (catalog ?? []).compactMap { item in
            guard item.scope == "expense", item.path.hasPrefix(root + CatalogItem.separator) else { return nil }
            return item.path
        }
    }

    var accountKinds: [String] {
        LedgerAccount.kinds + (catalog ?? []).filter { $0.scope == "account" }.map { "custom:" + $0.path }
    }

    func choices(_ scope: String) -> [String] {
        let custom = (catalog ?? []).filter { $0.scope == scope }
        let roots = CatalogItem.defaults(scope) + custom.filter { $0.parts.count == 1 }.map(\.path)
        let children = Dictionary(grouping: custom.filter { $0.parts.count == 2 }) { $0.parts[0] }
        return roots.flatMap { [$0] + (children[$0] ?? []).map(\.path) }
    }
}

extension Store {
    var accountKinds: [String] { workspace?.accountKinds ?? LedgerAccount.kinds }

    func accountIcon(_ kind: String) -> CatalogArtwork? {
        workspace?.catalogIcons?["account"]?[AssetKind.appearance(kind).title]
    }

    func changeCatalog(scope: String, previous: String, path: String, artwork: CatalogArtwork? = nil) async throws {
        guard snapshot?.version != nil else { throw Failure("请先升级记账服务并刷新账本") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let body = try encoder.encode(["scope": scope, "previous": previous, "path": path, "icon": artwork?.raw ?? ""])
        do {
            try await syncWorkspace("workspace/catalog", "POST", body) { next in
                let choices = next.choices(scope)
                guard path.isEmpty || (choices.contains(path) && next.catalogIcons?[scope]?[path] == artwork),
                      path == previous || !choices.contains(previous) else { throw Failure.invalidResponse }
            }
        } catch let failure as Failure where failure.uncertainWrite || failure.status == 409 {
            try await syncWorkspace()
            throw failure
        }
    }
}
