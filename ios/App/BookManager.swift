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
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .ledgerPrimaryButton()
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
            .ledgerScene()
            .refreshable { await store.refresh() }
            .navigationTitle("账本管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("books.done")
                }
            }
            .disabled(store.busy)
            .sheet(item: $editing) { book in
                BookEditor(book: book).reportErrors(store)
            }
        }
    }

    @ViewBuilder private func card(_ book: LedgerBook, entries: [Entry]) -> some View {
        let selected = store.currentBook?.id == book.id
        let summary = LedgerSummary(entries: entries, month: month)
        let content = HStack(spacing: 8) {
            Button {
                if book.archived {
                    editing = book
                } else {
                    store.selectBook(book.id)
                    dismiss()
                }
            } label: {
                HStack(spacing: 14) {
                    BookCover(symbol: book.icon, selected: selected)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Text(book.name).font(.headline)
                            if selected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(LedgerStyle.accent)
                                    .accessibilityLabel("当前账本")
                            }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 16) { metrics(summary) }
                                .fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 6) { metrics(summary) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("books.choose." + book.id)
            Button { editing = book } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .ledgerGlass(in: Circle())
            .accessibilityLabel("管理" + book.name)
            .accessibilityIdentifier("books.edit." + book.id)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 16)
        .foregroundStyle(LedgerStyle.ink)
        if selected {
            content.ledgerHero()
        } else {
            content.ledgerPanel()
        }
    }

    @ViewBuilder private func metrics(_ summary: LedgerSummary) -> some View {
        metric("支出", summary.spent)
        metric("收入", summary.income)
    }

    private func metric(_ title: String, _ cents: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(LedgerMoney.display(cents))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }
}

// 封面用暖色标记当前账本，管理入口单独保留为玻璃按钮。
private struct BookCover: View {
    let symbol: String
    let selected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let color = selected ? LedgerStyle.honey : LedgerStyle.sky
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(selected ? LedgerStyle.forest : LedgerStyle.ink)
            .padding(.leading, 4)
            .frame(width: 52, height: 68)
            .background(color.gradient, in: shape)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(0.12))
                    .frame(width: 2)
                    .padding(.vertical, 7)
                    .padding(.leading, 7)
            }
            .overlay { shape.strokeBorder(LedgerStyle.rim, lineWidth: 1) }
            .accessibilityHidden(true)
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
                    HStack(spacing: 14) {
                        BookCover(symbol: icon, selected: true)
                        TextField("账本名称", text: $name).accessibilityIdentifier("books.name")
                            .font(.headline)
                    }
                    .padding(.vertical, 4)
                } footer: {
                    if nameTaken { Text("已有同名账本，请换一个名称。") }
                    else if !name.trimmed.isEmpty && !name.trimmed.validName { Text("名称不超过 32 个字符。") }
                    else if book.primary { Text("主账本可以更名，不能归档或删除。") }
                }
                .listRowBackground(LedgerRowBackground())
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
                                        .background(icon == symbol ? LedgerStyle.honey : LedgerStyle.accent.opacity(0.09),
                                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous))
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
                .listRowBackground(LedgerRowBackground())
                if book.revision > 0 && !book.primary {
                    management.listRowBackground(LedgerRowBackground())
                }
            }
            .scrollContentBackground(.hidden)
            .ledgerScene()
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
