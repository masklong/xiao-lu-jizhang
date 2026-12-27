import SwiftUI

struct BookManager: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: LedgerBook?
    let month: Date

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("\(LedgerDate.monthTitle(month)) · 家庭共享")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    let records = Dictionary(grouping: store.allEntries, by: \.bookId)
                    ForEach(store.books.filter { !$0.archived }) { book in
                        card(book, entries: records[book.id] ?? [])
                    }
                    Button {
                        editing = LedgerBook(name: "", icon: "book.closed.fill")
                    } label: {
                        Label("新建账本", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .font(.headline)
                            .foregroundStyle(LedgerStyle.forest)
                            .background(LedgerStyle.honey, in: Capsule())
                    }
                    .accessibilityIdentifier("books.add")
                    if store.books.contains(where: \.archived) {
                        Text("已归档").font(.headline).padding(.top, 8)
                        ForEach(store.books.filter(\.archived)) { book in
                            card(book, entries: records[book.id] ?? [])
                        }
                    }
                    Text("切换只影响这台设备。各账本分别统计收支和预算，资产账户由全家共用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(18)
            }
            .background(LedgerStyle.paper)
            .refreshable { await store.refresh() }
            .navigationTitle("账本管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("完成") { dismiss() }.accessibilityIdentifier("books.done")
            }
            .disabled(store.busy)
            .sheet(item: $editing) { book in
                BookEditor(book: book).reportErrors(store)
            }
        }
    }

    private func card(_ book: LedgerBook, entries: [Entry]) -> some View {
        let selected = store.currentBook?.id == book.id
        let summary = LedgerSummary(entries: entries, month: month)
        return HStack(spacing: 4) {
            Button {
                if book.archived {
                    editing = book
                } else {
                    store.selectBook(book.id)
                    dismiss()
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: book.icon)
                        .font(.title3)
                        .foregroundStyle(selected ? LedgerStyle.forest : LedgerStyle.accent)
                        .frame(width: 48, height: 62)
                        .background(selected ? LedgerStyle.honey : LedgerStyle.paper, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(alignment: .leading) { Rectangle().frame(width: 2, height: 46).opacity(0.13).padding(.leading, 6) }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(book.name).font(.headline).lineLimit(2)
                            if selected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(LedgerStyle.accent)
                                    .accessibilityLabel("当前账本")
                            }
                        }
                        Text("支出 " + LedgerMoney.display(summary.spent))
                        Text("收入 " + LedgerMoney.display(summary.income))
                    }
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("books.choose." + book.id)
            Button { editing = book } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .frame(width: 44, height: 50)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("管理" + book.name)
            .accessibilityIdentifier("books.edit." + book.id)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 16)
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .foregroundStyle(LedgerStyle.ink)
        .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 20).stroke(LedgerStyle.accent, lineWidth: 1.5) }
        }
    }
}

private struct BookEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var icon: String
    @State private var action: BookAction?
    let book: LedgerBook

    private enum BookAction {
        case archive, delete
    }

    private static let templates = [
        ("日常", "book.closed.fill"), ("家庭", "house.fill"), ("旅行", "airplane"), ("育儿", "teddybear.fill"),
        ("装修", "paintbrush.fill"), ("宠物", "pawprint.fill"), ("生意", "briefcase.fill"), ("学习", "graduationcap.fill"),
        ("婚礼", "heart.fill"), ("汽车", "car.fill"), ("运动", "figure.run"), ("礼金", "gift.fill")
    ]

    init(book: LedgerBook) {
        self.book = book
        _name = State(initialValue: book.name)
        _icon = State(initialValue: book.icon)
    }

    private var canDelete: Bool {
        !store.allEntries.contains { $0.bookId == book.id }
            && store.workspace?.budgets.contains { $0.bookId == book.id } == false
    }

    private var nameTaken: Bool {
        store.books.contains { $0.id != book.id && $0.name == name.trimmed }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: icon).foregroundStyle(LedgerStyle.accent)
                        TextField("账本名称", text: $name).accessibilityIdentifier("books.name")
                    }
                } footer: {
                    if nameTaken { Text("已有同名账本，请换一个名称。") }
                    else if !name.trimmed.isEmpty && !name.trimmed.validName { Text("名称不超过 32 个字符。") }
                    else if book.primary { Text("主账本可以更名，不能归档或删除。") }
                }
                Section("选择封面") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62))], spacing: 16) {
                        ForEach(Self.templates, id: \.1) { title, symbol in
                            Button {
                                icon = symbol
                                if book.revision == 0 && (name.trimmed.isEmpty || Self.templates.contains(where: { $0.0 + "账本" == name })) {
                                    name = title + "账本"
                                }
                            } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: symbol)
                                        .font(.title3)
                                        .frame(width: 46, height: 46)
                                        .foregroundStyle(icon == symbol ? LedgerStyle.forest : LedgerStyle.accent)
                                        .background(icon == symbol ? LedgerStyle.honey : LedgerStyle.paper,
                                                    in: RoundedRectangle(cornerRadius: 12))
                                    Text(title).font(.footnote).foregroundStyle(LedgerStyle.ink)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(icon == symbol ? .isSelected : [])
                            .accessibilityIdentifier("books.icon." + title)
                        }
                    }
                    .padding(.vertical, 8)
                }
                if book.revision > 0 && !book.primary { management }
            }
            .scrollContentBackground(.hidden)
            .background(LedgerStyle.paper)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(book.revision == 0 ? "新建账本" : "编辑账本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var updated = book
                        updated.name = name.trimmed
                        updated.icon = icon
                        save(updated)
                    }
                    .disabled(!name.trimmed.validName || nameTaken)
                    .accessibilityIdentifier("books.save")
                }
            }
            .confirmationDialog(action == .delete ? "删除后不可恢复，全家都将无法访问此账本。" : "归档后全家都无法继续在此记账。历史流水和账户余额保留。",
                                isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
                                titleVisibility: .visible, presenting: action) { pending in
                switch pending {
                case .archive:
                    Button("确认归档", role: .destructive) { toggleArchive() }
                case .delete:
                    Button("确认删除账本", role: .destructive) {
                        Task {
                            await store.run {
                                try await store.deleteBook(book)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .disabled(store.busy)
            .interactiveDismissDisabled(store.busy)
        }
    }

    private var management: some View {
        Section {
            if book.archived {
                Button("恢复账本") { toggleArchive() }.accessibilityIdentifier("books.restore")
            } else {
                Button("归档账本") { action = .archive }.accessibilityIdentifier("books.archive")
            }
            Button("删除账本", role: .destructive) { action = .delete }
                .disabled(!canDelete)
                .accessibilityIdentifier("books.delete")
        } footer: {
            if !canDelete { Text("仍有关联流水或预算，只能归档。") }
        }
    }

    private func toggleArchive() {
        var updated = book
        updated.archived.toggle()
        save(updated)
    }

    private func save(_ value: LedgerBook) {
        Task {
            await store.run {
                try await store.saveBook(value)
                dismiss()
            }
        }
    }
}
