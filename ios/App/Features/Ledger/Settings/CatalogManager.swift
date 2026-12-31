import SwiftUI

struct CatalogManager: View {
    @EnvironmentObject private var store: Store
    @State private var scope = "expense"
    @State private var editing: CatalogDraft?
    @State private var removing: CatalogItem?
    let accounts: Bool

    private var group: String { accounts ? "account" : scope }

    var body: some View {
        let choices = store.workspace?.choices(group) ?? []
        // 管理页将自定义类型放在添加按钮下方，保存后可立即核对。
        let names = accounts ? Array(choices.dropFirst(LedgerAccount.kinds.count)) + CatalogItem.defaults(group) : choices
        List {
            if !accounts {
                Picker("收支方向", selection: $scope) {
                    Text("支出").tag("expense")
                    Text("收入").tag("income")
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                Button(accounts ? "添加账户类型" : "添加一级分类", systemImage: "plus.circle") {
                    editing = CatalogDraft(scope: group)
                }
                .accessibilityIdentifier("catalog.add")
                ForEach(names, id: \.self) { path in
                    row(CatalogItem(scope: group, path: path))
                }
            } footer: {
                Text("设置适用于当前空间的全部账本。内置项目保留，已有子分类或关联记录的项目不能改名或删除。")
            }
            .listRowBackground(LedgerRowBackground())
        }
        .disabled(store.busy)
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .navigationTitle(accounts ? "账户类型管理" : "收支分类管理")
        .sheet(item: $editing) { draft in
            CatalogEditor(draft: draft).ledgerSheet()
        }
        .confirmationDialog("删除「" + (removing?.path ?? "") + "」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("确认删除", role: .destructive) {
                Task { await store.runSaving { try await store.changeCatalog(scope: item.scope, previous: item.path, path: "") } }
            }
        }
        .refreshable { await store.refresh() }
    }

    private func row(_ item: CatalogItem) -> some View {
        let child = item.parts.count == 2
        let custom = !CatalogItem.defaults(group).contains(item.path)
        return HStack {
            if accounts {
                let kind = store.accountKinds.first { AssetKind.appearance($0).title == item.path } ?? "other"
                AssetKindIcon(kind: kind)
            } else {
                if child { Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).padding(.leading, 12) }
                CategoryIcon(category: item.path, expense: group == "expense")
            }
            Text(item.parts.last ?? item.path).font(child ? .subheadline : .body)
            Spacer()
            Menu {
                if group == "expense" && !child {
                    Button("添加二级分类", systemImage: "plus") {
                        editing = CatalogDraft(scope: group, parent: item.path)
                    }
                }
                Button(custom ? "编辑名称与图标" : "更换图标", systemImage: "paintbrush") {
                    editing = CatalogDraft(scope: group, parent: child ? item.parts[0] : "", previous: item.path,
                                           artwork: store.workspace?.catalogIcons?[group]?[item.path])
                }
                .accessibilityIdentifier("catalog.edit")
                if custom {
                    Button("删除", systemImage: "trash", role: .destructive) { removing = item }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("管理" + item.path)
            .accessibilityIdentifier("catalog.manage." + item.path)
        }
    }
}

private struct CatalogDraft: Identifiable {
    let id = UUID()
    let scope: String
    var parent = ""
    var previous = ""
    var artwork: CatalogArtwork?

    var builtIn: Bool { CatalogItem.defaults(scope).contains(previous) }
    var defaultSymbol: String {
        if scope != "account" { return LedgerCategory.appearance(previous.isEmpty ? parent : previous).symbol }
        let kind = LedgerAccount.kinds.first { AssetKind.appearance($0).title == previous }
        return AssetKind.appearance(kind ?? "wallet").symbol
    }
}

private struct CatalogEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var artwork: CatalogArtwork?
    @State private var processing = false
    let draft: CatalogDraft

    init(draft: CatalogDraft) {
        self.draft = draft
        _artwork = State(initialValue: draft.artwork)
        _name = State(initialValue: draft.previous.components(separatedBy: CatalogItem.separator).last ?? "")
    }

    var body: some View {
        let prefix = draft.parent.isEmpty ? "" : draft.parent + CatalogItem.separator
        let path = prefix + name.trimmed
        let duplicate = path != draft.previous && store.workspace?.choices(draft.scope).contains(path) == true
        let changed = path != draft.previous || artwork != draft.artwork
        NavigationStack {
            Form {
                Section {
                    if !draft.parent.isEmpty { LabeledContent("一级分类", value: draft.parent) }
                    if draft.builtIn {
                        LabeledContent("名称", value: name)
                    } else {
                        TextField("名称", text: $name).accessibilityIdentifier("catalog.name")
                    }
                } footer: {
                    if duplicate {
                        Text("已存在同名项目")
                    } else if !draft.builtIn {
                        Text("完整名称最多 32 个字符，名称中不能使用斜杠。")
                    }
                }
                .listRowBackground(LedgerRowBackground())
                ArtworkPicker(artwork: $artwork, processing: $processing, fallback: draft.defaultSymbol,
                              inherited: store.workspace?.catalogIcons?[draft.scope]?[draft.parent])
            }
            .disabled(store.busy)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .ledgerScene()
            .navigationTitle(draft.previous.isEmpty ? "添加" : "编辑图标与名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(store.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            await store.runSaving {
                                try await store.changeCatalog(scope: draft.scope, previous: draft.previous, path: path, artwork: artwork)
                                dismiss()
                            }
                        }
                    }
                    .disabled(store.busy || processing || !changed || duplicate || name.trimmed.isEmpty || !path.validName || name.contains("/"))
                    .accessibilityIdentifier("catalog.save")
                }
            }
        }
        .interactiveDismissDisabled(store.busy || changed)
        .presentationDetents([.large])
        .reportErrors(store)
    }
}
