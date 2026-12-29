import SwiftUI

struct BookManager: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing: LedgerBook?
    @State private var showArchived = false
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    let month: Date

    var body: some View {
        NavigationStack {
            ScrollView {
                // 只为可见账本计算月度收支，避免展开归档时同时创建全部卡片。
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text("\(LedgerDate.monthTitle(month)) · 家庭共享")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LedgerStyle.secondary)
                    let records = store.entriesByBook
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
                    Text("切换只影响本机。各账本分开统计收支和预算，共用资产账户。")
                        .font(.footnote).lineSpacing(3)
                        .foregroundStyle(LedgerStyle.secondary)
                    let archived = store.books.filter(\.archived)
                    if !archived.isEmpty {
                        Button {
                            withAnimation(LedgerMotion.reveal.animation(reduceMotion: reduceMotion)) {
                                showArchived.toggle()
                            }
                        } label: {
                            HStack {
                                Label("已归档（\(archived.count)）", systemImage: "archivebox")
                                    .ledgerReplacement(archived.count)
                                Spacer()
                                LedgerChevron(expanded: showArchived)
                            }
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityValue(showArchived ? "已展开" : "已收起")
                        .accessibilityIdentifier("books.archived")
                        if showArchived {
                            ForEach(archived) { book in
                                card(book, entries: records[book.id] ?? [])
                                    .transition(.ledgerReveal)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .ledgerScene()
            .safeAreaInset(edge: .top, spacing: 0) { SyncFailureNotice() }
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

    private func card(_ book: LedgerBook, entries: [Entry]) -> some View {
        let selected = store.currentBook?.id == book.id
        let summary = LedgerSummary(entries: entries, month: month)
        return HStack(spacing: 8) {
            Button {
                if book.archived {
                    editing = book
                } else {
                    if !selected { store.selectBook(book.id) }
                    dismiss()
                }
            } label: {
                HStack(spacing: 14) {
                    BookCover(symbol: book.icon, selected: selected)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Text(book.name).font(.headline).ledgerReplacement(book.name)
                            if selected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(LedgerStyle.accent)
                                    .transition(.ledgerCheck)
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
            .ledgerPress()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(book.archived ? "打开编辑，可恢复此账本" : "")
            .accessibilityIdentifier("books.choose." + book.id)
            Button { editing = book } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .ledgerPress()
            .background(selected ? LedgerStyle.surface : LedgerStyle.sky, in: Circle())
            .accessibilityLabel("管理" + book.name)
            .accessibilityIdentifier("books.edit." + book.id)
        }
        .padding(16)
        .foregroundStyle(LedgerStyle.ink)
        .background(selected ? LedgerStyle.sky : LedgerStyle.surface,
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .ledgerMotion(.selection, value: selected)
    }

    @ViewBuilder private func metrics(_ summary: LedgerSummary) -> some View {
        metric("支出", summary.spent)
        metric("收入", summary.income)
    }

    private func metric(_ title: String, _ cents: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(LedgerStyle.secondary)
            Text(hidden ? "••••" : LedgerMoney.display(cents))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .ledgerNumber(hidden ? nil : cents)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
    }
}

// 当前账本和编辑预览共用暖黄封面，勾选标志不依赖颜色。
private struct BookCover: View {
    let symbol: String
    let selected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let color = selected ? LedgerStyle.honey : LedgerStyle.sky
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(selected ? LedgerStyle.forest : LedgerStyle.ink)
            .ledgerSymbol(symbol)
            .padding(.leading, 4)
            .frame(width: 52, height: 68)
            .background(color, in: shape)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(0.12))
                    .frame(width: 2)
                    .padding(.vertical, 7)
                    .padding(.leading, 7)
            }
            .accessibilityHidden(true)
    }
}

// 封面只更新自动命名的草稿。即使手输名称恰好与模板相同，也不覆盖。
struct BookDraft {
    let original: LedgerBook
    private(set) var name: String
    private(set) var icon: String
    private var namedByUser = false

    init(_ book: LedgerBook) {
        original = book
        name = book.name
        icon = book.icon
    }

    var changed: Bool { name.trimmed != original.name || icon != original.icon }

    var value: LedgerBook {
        var updated = original
        updated.name = name.trimmed
        updated.icon = icon
        return updated
    }

    mutating func rename(_ text: String) {
        name = text
        namedByUser = !text.trimmed.isEmpty
    }

    mutating func chooseCover(_ symbol: String, title: String, books: [LedgerBook]) {
        icon = symbol
        guard original.revision == 0, !namedByUser else { return }
        let taken = Set(books.map(\.name))
        let base = title + "账本"
        name = base
        var number = 2
        while taken.contains(name) {
            name = base + " \(number)"
            number += 1
        }
    }
}

private struct BookEditor: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BookDraft
    @State private var action: BookAction?
    private var book: LedgerBook { draft.original }

    private enum BookAction {
        case archive, delete
    }

    private static let templates = [
        ("日常", "book.closed.fill"), ("家庭", "house.fill"), ("旅行", "airplane"), ("育儿", "teddybear.fill"),
        ("装修", "paintbrush.fill"), ("宠物", "pawprint.fill"), ("生意", "briefcase.fill"), ("学习", "graduationcap.fill"),
        ("婚礼", "heart.fill"), ("汽车", "car.fill"), ("运动", "figure.run"), ("礼金", "gift.fill")
    ]

    init(book: LedgerBook) {
        _draft = State(initialValue: BookDraft(book))
    }

    private var canDelete: Bool {
        store.entriesByBook[book.id, default: []].isEmpty
            && store.workspace?.budgets.contains { $0.bookId == book.id } == false
    }

    var body: some View {
        let name = draft.name.trimmed
        let duplicate = store.books.first { $0.id != book.id && $0.name == name }
        let latest = store.books.first { $0.id == book.id }
        let stale = book.revision > 0 && book != latest
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 18) {
                        if stale {
                            changedElsewhere(latest)
                                .transition(.ledgerReveal)
                        }
                        HStack(spacing: 14) {
                            BookCover(symbol: draft.icon, selected: true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("账本名称").font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                                TextField(book.revision == 0 ? "输入名称或选择下方封面" : "输入账本名称",
                                          text: Binding(get: { draft.name }, set: { draft.rename($0) }))
                                    .font(.headline)
                                    .submitLabel(.done)
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("books.name")
                            }
                        }
                        .padding(16)
                        .ledgerPanel()
                        if let duplicate {
                            Text(duplicate.archived ? "同名账本已归档，可从「已归档」恢复，或换一个名称。" : "已有同名账本，请换一个名称。")
                                .font(.footnote).foregroundStyle(.red)
                        } else if !name.isEmpty && !name.validName {
                            Text("名称最多 32 个字符。").font(.footnote).foregroundStyle(.red)
                        } else if book.primary {
                            Text("主账本可以更名，不能归档或删除。").font(.footnote).foregroundStyle(LedgerStyle.secondary)
                        }
                    }
                    .ledgerMotion(value: stale)
                    .ledgerMotion(.feedback, value: duplicate?.id)
                    .ledgerMotion(.feedback, value: !name.isEmpty && !name.validName)

                    VStack(alignment: .leading, spacing: 18) {
                        covers
                        if book.revision > 0 && !stale {
                            if draft.changed {
                                Button("还原本次修改", systemImage: "arrow.uturn.backward") {
                                    draft = BookDraft(book)
                                }
                                .frame(minHeight: 44)
                                .transition(.ledgerReveal)
                                .accessibilityIdentifier("books.reset")
                            } else if !book.primary {
                                management.transition(.ledgerReveal)
                            }
                        }
                    }
                    .ledgerMotion(.feedback, value: draft.changed)
                    .ledgerMotion(value: stale)
                }
                .foregroundStyle(LedgerStyle.ink)
                .padding(18)
            }
            .scrollDismissesKeyboard(.interactively)
            .ledgerScene()
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(book.revision == 0 ? "新建账本" : "编辑账本")
            .editorActions("books", busy: store.busy, dismiss: dismiss,
                           canSave: draft.changed && name.validName && duplicate == nil && !stale, changed: draft.changed) {
                save(draft.value)
            }
            .confirmationDialog(action == .delete ? "永久删除「\(book.name)」？全家都将无法再使用这个账本。" : "归档「\(book.name)」？全家将暂停在这里记账，历史流水和余额保留，可随时恢复。",
                                isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
                                titleVisibility: .visible, presenting: action) { pending in
                switch pending {
                case .archive:
                    Button("确认归档", role: .destructive) { toggleArchive() }
                case .delete:
                    Button("确认删除账本", role: .destructive) {
                        save(book, deleting: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private func changedElsewhere(_ latest: LedgerBook?) -> some View {
        if let latest {
            Text("家人已修改这个账本，最新名称为「\(latest.name)」。")
            Button("使用新版", systemImage: "arrow.clockwise") { draft = BookDraft(latest) }
                .accessibilityHint("只替换当前草稿，不会修改家人的账本")
                .accessibilityIdentifier("books.reload")
        } else {
            Text("家人已删除这个账本，无法再保存。")
        }
    }

    private var covers: some View {
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4)
        return VStack(alignment: .leading, spacing: 12) {
            Text("选择封面").font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(Self.templates, id: \.1) { title, symbol in
                    let selected = draft.icon == symbol
                    Button {
                        draft.chooseCover(symbol, title: title, books: store.books)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: symbol)
                                .font(.title3)
                                .frame(width: 44, height: 44)
                                .foregroundStyle(selected ? LedgerStyle.forest : LedgerStyle.accent)
                                .background(selected ? LedgerStyle.honey : LedgerStyle.sky,
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(alignment: .bottomTrailing) {
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption.bold())
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, LedgerStyle.action)
                                            .background(.white, in: Circle())
                                            .offset(x: 2, y: 1)
                                            .transition(.ledgerCheck)
                                            .accessibilityHidden(true)
                                    }
                                }
                            Text(title).font(.footnote.weight(selected ? .semibold : .regular))
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .ledgerMotion(.selection, value: selected)
                    }
                    .ledgerPress()
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("books.icon." + title)
                }
            }
            .sensoryFeedback(.selection, trigger: draft.icon)
            .padding(16)
            .ledgerPanel()
        }
    }

    private var management: some View {
        let row = typeSize.ledgerRow(spacing: 12)
        let unused = canDelete
        return VStack(alignment: .leading, spacing: 8) {
            row {
                Button {
                    if book.archived { toggleArchive() }
                    else { action = .archive }
                } label: {
                    Label(book.archived ? "恢复账本" : "归档账本", systemImage: "archivebox")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier(book.archived ? "books.restore" : "books.archive")
                Button(role: .destructive) { action = .delete } label: {
                    Label("删除账本", systemImage: "trash")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(!unused)
                .accessibilityIdentifier("books.delete")
            }
            .font(.subheadline.weight(.medium))
            .ledgerPanel()
            if !unused {
                Text("仍有关联流水或预算，暂时无法删除。")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
        }
    }

    private func toggleArchive() {
        var updated = book
        updated.archived.toggle()
        save(updated)
    }

    private func save(_ value: LedgerBook, deleting: Bool = false) {
        Task {
            await store.runSaving {
                if try await store.saveBook(value, deleting: deleting) { dismiss() }
            }
        }
    }
}
