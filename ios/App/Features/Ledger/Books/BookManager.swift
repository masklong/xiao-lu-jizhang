import SwiftUI

// 标题在封面下方，独立管理按钮跟随标题居中，长名称和辅助字号下也不遮挡封面。
private enum BookTitleLine: AlignmentID {
    static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
        dimensions[VerticalAlignment.center]
    }
}

struct BookManager: View {
    private let titleLine = VerticalAlignment(BookTitleLine.self)
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var openingID: String?
    @State private var shelving = true
    @State private var editing: LedgerBook?
    @State private var showArchived = false
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    let month: Date

    var body: some View {
        NavigationStack {
            ScrollView {
                // 只为可见账本计算月度收支，避免展开归档时同时创建全部卡片。
                LazyVStack(alignment: .leading, spacing: 14) {
                    Text("\(LedgerDate.monthTitle(month)) · \(store.visibility)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(LedgerStyle.secondary)
                    shelf(store.books.filter { !$0.archived })
                    if store.allows(.write) {
                        Button {
                            editing = LedgerBook(name: "", icon: "book.closed.fill")
                        } label: {
                            Label("新建账本", systemImage: "plus")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .ledgerPrimaryButton()
                        .accessibilityIdentifier("books.add")
                    }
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
                            shelf(archived).transition(.ledgerReveal)
                        }
                    }
                }
                .padding(18)
            }
            .overlayPreferenceValue(CoverPositions.self) { frames in
                if let openingID {
                    if let origin = frames[openingID], let current = store.currentBook,
                       current.id == openingID, !reduceMotion {
                        GeometryReader { area in
                            CoverLift(symbol: current.icon, origin: area[origin], size: area.size) {
                                if self.openingID == openingID { dismiss() }
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    } else {
                        // 刷新或系统布局变化移除了原卡片，直接结束面板，避免停在禁用态。
                        Color.clear.onAppear { dismiss() }
                    }
                }
            }
            .onAppear {
                withAnimation(LedgerMotion.closeBook.animation(reduceMotion: reduceMotion)) {
                    shelving = false
                }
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
            .disabled(store.busy || openingID != nil)
            .sheet(item: $editing) { book in
                BookEditor(book: book).reportErrors(store).ledgerSheet()
            }
        }
    }

    private func shelf(_ books: [LedgerBook]) -> some View {
        let records = store.entriesByBook
        let count = typeSize >= .xxLarge || books.count < 2 ? 1 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: count)
        return LazyVGrid(columns: columns, spacing: 24) {
            ForEach(books) { book in
                card(book, summary: LedgerSummary(entries: records[book.id] ?? [], month: month))
                    .frame(maxWidth: typeSize >= .xxLarge ? .infinity : 200)
            }
        }
        .padding(.vertical, 8)
    }

    // 选择立即生效，动画只负责面板退场，不在完成回调里写回账本。
    private func choose(_ book: LedgerBook) {
        guard openingID == nil, !store.busy else { return }
        if book.archived {
            if store.allows(.write) { editing = book }
            return
        }
        if store.currentBook?.id != book.id { store.selectBook(book.id) }
        guard store.currentBook?.id == book.id, store.error == nil else { return }
        guard !reduceMotion else {
            dismiss()
            return
        }
        openingID = book.id
    }

    private func card(_ book: LedgerBook, summary: LedgerSummary) -> some View {
        let selected = store.currentBook?.id == book.id
        return Button { choose(book) } label: {
            VStack(alignment: .leading, spacing: 8) {
                BookCover(symbol: book.icon, opening: selected && shelving && !reduceMotion ? 0.45 : 0)
                    .frame(maxWidth: 174)
                    .anchorPreference(key: CoverPositions.self, value: .bounds) { [book.id: $0] }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2).symbolRenderingMode(.palette)
                                .foregroundStyle(LedgerStyle.onAccent, LedgerStyle.accent)
                                .background(LedgerStyle.surface, in: Circle())
                                .transition(.ledgerCheck)
                                .accessibilityLabel("当前账本")
                        }
                    }
                    .frame(maxWidth: .infinity)
                Text(book.name).font(.headline).ledgerReplacement(book.name)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.trailing, 44)
                    .alignmentGuide(titleLine) { $0[VerticalAlignment.center] }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { metrics(summary) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { metrics(summary) }
                }
            }
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .foregroundStyle(LedgerStyle.ink)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(book.archived && store.allows(.write) ? "打开编辑，可恢复此账本" : "")
        .accessibilityIdentifier("books.choose." + book.id)
        .overlay(alignment: Alignment(horizontal: .trailing, vertical: titleLine)) {
            if store.allows(.write) {
                Button { editing = book } label: {
                    Image(systemName: "ellipsis").font(.headline)
                        .frame(width: 34, height: 34)
                        .ledgerDisc()
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .ledgerPress()
                .accessibilityLabel("管理" + book.name)
                .accessibilityIdentifier("books.edit." + book.id)
            }
        }
        .opacity(openingID == book.id ? 0 : 1)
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
                            BookCover(symbol: draft.icon)
                                .frame(width: 72)
                                .ledgerMotion(.selection, value: draft.icon)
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
                                .font(.footnote).foregroundStyle(LedgerStyle.coral)
                        } else if !name.isEmpty && !name.validName {
                            Text("名称最多 32 个字符。").font(.footnote).foregroundStyle(LedgerStyle.coral)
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
                ForEach(CoverDesign.choices) { design in
                    let title = design.title
                    let symbol = design.symbol
                    let selected = draft.icon == symbol
                    Button {
                        draft.chooseCover(symbol, title: title, books: store.books)
                    } label: {
                        VStack(spacing: 5) {
                            BookCover(symbol: symbol)
                                .frame(maxWidth: 50)
                                .overlay(alignment: .bottomTrailing) {
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.caption.bold())
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(LedgerStyle.onAccent, LedgerStyle.accent)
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
            .padding(.vertical, 6)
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
