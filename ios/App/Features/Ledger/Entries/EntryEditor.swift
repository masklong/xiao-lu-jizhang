import SwiftUI

struct EntryEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @Namespace private var kindSelection
    @FocusState private var focus: EditorField?
    @State private var draft: EntryDraft
    @State private var form: EntryForm
    @State private var confirmingDeletion = false
    @State private var finished = false
    @State private var pending: EntrySubmission?
    @State private var retired = false
    @State private var verifying = false
    @State private var splitting = false
    @State private var flight: EntryFlight?
    @Namespace private var splitTransition
    @State private var checkingDifference = false
    @State private var feedback: String?

    let onRemoved: () -> Void
    let onSave: (Date, Entry) -> Void

    init(draft: EntryDraft, onRemoved: @escaping () -> Void, onSave: @escaping (Date, Entry) -> Void) {
        self.onRemoved = onRemoved
        _draft = State(initialValue: draft)
        _form = State(initialValue: EntryForm(draft))
        self.onSave = onSave
    }

    private var title: String {
        if draft.template != nil { return "再记一笔" }
        return draft.entry == nil ? "记一笔" : "编辑记录"
    }

    private var categories: [String] {
        let scope = form.expense ? "expense" : "income"
        let defaults = store.workspace?.choices(scope) ?? CatalogItem.defaults(scope)
        if let entry = draft.entry, entry.expense == form.expense, !defaults.contains(entry.category) {
            return defaults + [entry.category]
        }
        return defaults
    }

    private var latest: Entry? { store.snapshot?.entriesByID[draft.recordID] }
    private var removed: Bool { !finished && draft.entry != nil && store.snapshot != nil && latest == nil }
    private var conflicted: Bool {
        guard !finished, let latest else { return false }
        return latest.revision != draft.entry?.revision
    }

    var body: some View {
        let invalidLink = store.workspace.flatMap { form.invalidLink(original: draft.entry, in: $0) }
        let invalidCategory = store.workspace.flatMap { form.categoryIssue(original: draft.entry, in: $0) }
        let blocked = finished || removed || retired || pending != nil || conflicted
        let changed = form.hasChanges(from: draft)
        NavigationStack {
            Group {
                if removed {
                    VStack(spacing: 12) {
                        LedgerEmptyState(symbol: "trash", title: "这笔记录已移除",
                                         message: "家人已删除这笔流水，账本已同步。")
                        Button("返回列表") { onRemoved(); dismiss() }.ledgerPrimaryButton()
                            .accessibilityIdentifier("editor.removed.back")
                    }
                    .padding(24)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 14) {
                                inputPanel(categoryIssue: invalidCategory)
                                metadata.id("links")
                                if let entry = draft.entry, !blocked, !changed { deleteButton(entry) }
                            }
                            .ledgerMotion(.feedback, value: draft.entry != nil && !blocked && !changed)
                            .disabled(pending != nil)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                // 方向切换不跟随键盘避让、分类网格增减或滚动偏移移动。
                                direction.disabled(pending != nil)
                                status(invalidLink, categoryIssue: invalidCategory, proxy: proxy).transition(.ledgerReveal)
                            }
                            .ledgerMotion(.feedback, value: verifying)
                            .ledgerMotion(.feedback, value: pending != nil || retired || conflicted)
                            .ledgerMotion(.feedback, value: invalidLink ?? feedback)
                            .ledgerMotion(.feedback, value: draft.template != nil && form.amount.isEmpty)
                            .ledgerMotion(.feedback, value: LedgerDate.key(form.date) > LedgerDate.key(Date()))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ledgerMotion(.feedback, value: removed)
            .ledgerScene()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if draft.entry != nil, !blocked, changed {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("还原本次修改", systemImage: "arrow.uturn.backward") {
                                form = EntryForm(draft)
                                feedback = nil
                                focus = nil
                            }
                        } label: { Label("更多操作", systemImage: "ellipsis") }
                        .accessibilityIdentifier("editor.more")
                    }
                }
            }
            .editorActions("editor", busy: store.busy, dismiss: dismiss,
                           canSave: changed && !blocked && invalidLink == nil && invalidCategory == nil
                               && form.record(for: draft) != nil,
                           changed: !removed && (changed || pending != nil), unconfirmed: pending?.rejected == false,
                           offersSave: !removed, save: save)
            .onAppear { if draft.entry == nil { focus = .amount } }
            .sheet(isPresented: $splitting) {
                if let total = LedgerMoney.cents(form.amount) {
                    let parents = Set(categories.compactMap { path in
                        ExpensePath(path).child.map { _ in ExpensePath(path).root }
                    })
                    SplitEditor(total: total, parts: form.splits, choices: categories.filter { !parents.contains($0) }) { parts in
                        form.splits = parts
                        if let first = parts?.first { form.category = first.category }
                    }
                    .splitDestination(splitTransition, reduced: reducedMotion)
                    .ledgerSheet()
                }
            }
            .sheet(isPresented: $checkingDifference) {
                if let latest, let workspace = store.workspace {
                    EntryComparison(form: form, latest: latest, workspace: workspace) {
                        useLatest(latest)
                    }
                    .ledgerSheet()
                } else {
                    Button("记录已移除，返回列表") { checkingDifference = false }
                        .ledgerPrimaryButton().ledgerSheet()
                }
            }
        }
        .tint(LedgerStyle.accent)
    }

    private var direction: some View {
        HStack(spacing: 4) {
            kindButton(true)
            kindButton(false)
        }
        .padding(3)
        .ledgerRail()
        .ledgerMotion(.selection, value: form.expense)
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .background(LedgerStyle.paper)
    }

    private func inputPanel(categoryIssue: String?) -> some View {
        VStack(spacing: 12) {
            let issue = LedgerMoney.inputError(form.amount)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    EditorAmountField(editor: .entry, text: $form.amount, focus: $focus)
                        .entryAnchor(.amount)
                    if form.expense {
                        splitButton
                    }
                }
                if let issue {
                    Text(issue).font(.caption).foregroundStyle(LedgerStyle.coral).accessibilityIdentifier("editor.amountError")
                        .ledgerReplacement(issue)
                }
            }
            .padding(.vertical, 4)
            .ledgerMotion(.feedback, value: issue != nil)
            if let parts = form.activeSplits {
                if let categoryIssue { Text(categoryIssue).foregroundStyle(LedgerStyle.coral).font(.footnote) }
                ForEach(parts) { part in
                    LabeledContent(part.category, value: hidden ? "••••" : LedgerMoney.display(Decimal(part.amount)))
                        .font(.subheadline.monospacedDigit())
                }
            }
            if form.activeSplits == nil { categoryGrid(categoryIssue) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .ledgerHero(form.expense ? .peach : .mint)
        .onChange(of: form.expense) { _, _ in flight = nil }
        .onChange(of: hidden) { _, _ in flight = nil }
        .overlayPreferenceValue(EntryAnchors.self) { anchors in
            if let flight, !hidden, !reducedMotion, let source = anchors[.category(flight.category)],
               let destination = anchors[.amount] {
                GeometryReader { proxy in
                    let from = proxy[source]
                    let to = proxy[destination]
                    EntryFlightLayer(flight: flight, start: CGPoint(x: from.midX, y: from.midY),
                                     end: CGPoint(x: to.minX + 12, y: to.midY)) {
                        // 快速连选时，只清理完成这一次飞行的图标。
                        if self.flight?.id == flight.id { self.flight = nil }
                    }
                    .id(flight.id)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    // 仅响应手动点选，草稿还原或切换收支方向不播放。
    private func chooseCategory(_ name: String) {
        guard name != form.category else { return }
        form.category = name
        if !reducedMotion && !hidden { flight = EntryFlight(category: name, expense: form.expense) }
    }

    @ViewBuilder private func categoryGrid(_ categoryIssue: String?) -> some View {
        let root = ExpensePath(form.category).root
        let roots = categories.filter { ExpensePath($0).child == nil }
        let children = form.expense ? store.workspace?.children(of: root) ?? [] : []
        EditorCategoryGrid(editor: .entry, choices: roots, selection: Binding(
            get: { root }, set: { choice in
                if choice != root || children.isEmpty { chooseCategory(choice) }
                if form.expense && store.workspace?.children(of: choice).isEmpty == false { focus = nil }
            }
        ), expense: form.expense)
        .id("roots")
        if !children.isEmpty || categoryIssue != nil {
            Divider()
            HStack {
                Text(root).font(.subheadline.bold())
                Spacer()
                Text(categoryIssue ?? (form.category == root ? "保留原一级分类" : "二级分类"))
                    .foregroundStyle(categoryIssue == nil ? LedgerStyle.secondary : LedgerStyle.coral)
                    .font(.footnote)
                    .accessibilityIdentifier("editor.categoryHint")
            }
            .id("children")
            EditorCategoryGrid(editor: .entry, choices: children,
                               selection: Binding(get: { form.category }, set: chooseCategory))
        }
    }

    private var splitButton: some View {
        let ready = LedgerMoney.cents(form.amount) != nil
        return Button {
            focus = nil
            splitting = true
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "circle.grid.2x1.fill").font(.headline)
                Text(form.splits.map { "\($0.count) 类" } ?? "拆分").font(.caption2.weight(.medium))
            }
            .frame(minWidth: 44, minHeight: 48)
            .foregroundStyle(ready ? LedgerStyle.teal : LedgerStyle.secondary)
            .contentShape(Rectangle())
        }
        .ledgerPress().disabled(!ready)
        .accessibilityLabel(form.splits == nil ? "拆分到多个分类" : "编辑拆分")
        .accessibilityHint(ready ? "按分类分配这笔支出" : "先填写有效金额")
        .accessibilityIdentifier("editor.split")
        .splitSource(splitTransition, reduced: reducedMotion)
    }

    private func kindButton(_ isExpense: Bool) -> some View {
        let selected = form.expense == isExpense
        return Button { form.expense = isExpense } label: {
            Text(isExpense ? "支出" : "收入")
                .font(.headline.weight(selected ? .bold : .medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .ledgerPress()
        .ledgerSelection(selected, in: kindSelection)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(isExpense ? "editor.expense" : "editor.income")
    }

    // 仅在日期、关联或服务器结果需要用户处理时占用额外空间。
    @ViewBuilder private func status(_ invalidLink: String?, categoryIssue: String?, proxy: ScrollViewProxy) -> some View {
        if verifying {
            ProgressView("正在核对账本…").font(.subheadline)
        } else if let pending {
            hint(pending.rejected ? "账本有变化，需读取最新记录" : "上次操作的结果还未确认",
                 action: "核对这笔", id: "verify") {
                Task {
                    await store.run {
                        verifying = true
                        defer { verifying = false }
                        resolve(try await pending.check(in: store), request: pending)
                    }
                }
            }
        } else if retired {
            hint("原记录已不可用。已保留输入，可另建草稿。", action: "另建草稿", id: "newDraft") {
                // 旧标识已被封存，仅在明确选择另建时换标识，不自动提交。
                draft = EntryDraft(entry: nil, date: form.date, bookId: form.bookId, newExpense: form.expense)
                retired = false
                feedback = nil
            }
        } else if conflicted {
            hint("家人已修改这笔记录", action: "对比修改", id: "compare") {
                focus = nil
                checkingDifference = true
            }
        } else if let invalidLink {
            hint(invalidLink, action: "查看关联", id: "reviewLink") {
                focus = nil
                withAnimation(LedgerMotion.change.animation(reduceMotion: reducedMotion)) {
                    proxy.scrollTo("links", anchor: .top)
                }
            }
        } else if let categoryIssue, form.activeSplits == nil, focus == .amount, LedgerMoney.cents(form.amount) != nil {
            // 小屏键盘可能遮住二级列表，金额填好后提供直接入口。
            let root = ExpensePath(form.category).root
            let hasChildren = form.expense && store.workspace?.children(of: root).isEmpty == false
            hint(categoryIssue, action: "选择分类", id: "reviewCategory") {
                focus = nil
                withAnimation(LedgerMotion.change.animation(reduceMotion: reducedMotion)) {
                    proxy.scrollTo(hasChildren ? "children" : "roots", anchor: .center)
                }
            }
        } else if let feedback {
            hint(feedback, action: "知道了", id: "checked") { self.feedback = nil }
        } else if let template = draft.template, form.amount.isEmpty {
            let account = store.accounts.first { $0.id == template.accountId && $0.id == form.accountId }
            let target = account.map { "，账户「" + $0.name + "」" } ?? ""
            let note = template.note.isEmpty ? "" : "和备注"
            Text("已带入分类" + note + target + "，请填写本次金额。")
                .font(.footnote).foregroundStyle(LedgerStyle.secondary)
        } else if LedgerDate.key(form.date) > LedgerDate.key(Date()) {
            hint("将记入未来日期 " + LedgerDate.key(form.date), action: "改为今天", id: "today") {
                form.date = Date()
            }
        }
    }

    private func hint(_ message: String, action: String, id: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(message).font(.subheadline).foregroundStyle(LedgerStyle.ink).ledgerReplacement(message)
            Spacer(minLength: 0)
            Button(action, action: perform)
                .font(.subheadline.bold()).frame(minHeight: 44)
                .accessibilityIdentifier("editor." + id)
        }
        .padding(.horizontal, 16)
        .background { LedgerPaper(tone: .honey, radius: 18) }
        .padding(.horizontal, 18)
        .background(LedgerStyle.paper)
    }

    @ViewBuilder private var associations: some View {
        let accounts = store.accounts.filter { !$0.archived || $0.id == draft.entry?.accountId }
        let selected = store.accounts.first { $0.id == form.accountId }
        if !accounts.isEmpty || form.accountId != nil {
            Menu {
                Button("不关联账户") { form.accountId = nil }
                ForEach(accounts) { account in
                    Button { form.accountId = account.id } label: {
                        Label {
                            Text(account.displayName)
                        } icon: {
                            CatalogMark(artwork: store.accountIcon(account.kind), fallback: AssetKind.appearance(account.kind).symbol, size: 22)
                        }
                    }
                    .accessibilityIdentifier("editor.account." + account.id)
                }
            } label: {
                selectionRow(title: "账户", icon: "creditcard",
                             value: selected?.displayName ?? (form.accountId == nil ? "不关联账户" : "账户已移除"))
            }
            .accessibilityIdentifier("editor.account")
            if let selected, selected.archived, selected.id == draft.entry?.accountId {
                Text("已归档账户可保留这笔历史关联，新流水不能再使用。")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
        }
        let books = store.books.filter { !$0.archived }
        if books.count > 1 || books.first?.id != form.bookId {
            Menu {
                ForEach(books) { book in
                    Button { form.bookId = book.id } label: { Label(book.name, systemImage: book.icon) }
                }
            } label: {
                let book = store.books.first { $0.id == form.bookId }
                selectionRow(title: "账本", icon: "books.vertical",
                             value: book.map { $0.name + ($0.archived ? "（已归档）" : "") } ?? "请选择账本")
            }
            .accessibilityIdentifier("editor.book")
        }
        if let original = draft.entry, let impact = form.impact(comparedTo: original) {
            Text(impact).font(.footnote).foregroundStyle(LedgerStyle.secondary).accessibilityIdentifier("editor.impact")
        }
    }

    private func selectionRow(title: String, icon: String, value: String) -> some View {
        HStack {
            Label(title, systemImage: icon).foregroundStyle(LedgerStyle.ink)
            Spacer()
            Text(value).lineLimit(2).ledgerReplacement(value)
            Image(systemName: "chevron.up.chevron.down").font(.caption)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) { associations }
                .ledgerMotion(.feedback, value: form.bookId)
                .ledgerMotion(.feedback, value: form.accountId)
            DatePicker(selection: $form.date, displayedComponents: .date) {
                Label("日期", systemImage: "calendar")
            }
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .frame(minHeight: 44)
            .accessibilityIdentifier("editor.date")
            HStack {
                Image(systemName: "pencil.line").foregroundStyle(LedgerStyle.accent)
                TextField("备注（选填）", text: $form.note, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focus, equals: .note)
                    .accessibilityIdentifier("editor.note")
                if focus == .note { HideKeyboardButton(focus: $focus) }
            }
            .frame(minHeight: 44)
            if form.noteTooLong || focus == .note {
                let count = form.note.trimmed.unicodeScalars.count
                Text(form.noteTooLong ? "备注过长，请删减 \(count - Entry.maxNoteLength) 字" : "\(count) / \(Entry.maxNoteLength)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(form.noteTooLong ? LedgerStyle.coral : LedgerStyle.secondary)
                    .ledgerMotion(.feedback, value: form.noteTooLong)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .ledgerPanel()
    }

    private func deleteButton(_ entry: Entry) -> some View {
        Button(role: .destructive) { confirmingDeletion = true } label: {
            Label("删除记录", systemImage: "trash")
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("editor.delete")
        .confirmationDialog(entry.deletionMessage(accounts: store.accounts, hidden: hidden),
                            isPresented: $confirmingDeletion, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                submit(EntrySubmission(item: entry, deleting: true))
            }
        }
    }

    private func save() {
        guard !retired, form.hasChanges(from: draft), let item = form.record(for: draft), let workspace = store.workspace,
              form.categoryIssue(original: draft.entry, in: workspace) == nil,
              form.invalidLink(original: draft.entry, in: workspace) == nil, pending == nil, !conflicted, !removed else { return }
        submit(EntrySubmission(item: item, deleting: false))
    }

    private func submit(_ request: EntrySubmission) {
        Task {
            await store.runSaving {
                defer { verifying = false }
                let result = try await request.submit(in: store) {
                    focus = nil
                    verifying = true
                }
                resolve(result, request: request)
            }
        }
    }

    private func resolve(_ result: EntrySubmission.Outcome, request: EntrySubmission) {
        pending = nil
        switch result {
        case .confirmed:
            if !request.deleting, let bookID = request.item.bookId, store.currentBook?.id != bookID,
               store.books.contains(where: { $0.id == bookID && !$0.archived }) {
                store.selectBook(bookID)
            }
            finish(request)
        case .pending(let submission):
            pending = submission
        case .retired:
            retired = true
        case .missing:
            feedback = "未找到这笔记录，草稿已保留。"
        case .unchanged:
            feedback = "账本仍是原记录，请核对草稿。"
        case .conflict:
            checkingDifference = true
        }
    }

    private func finish(_ request: EntrySubmission) {
        // 自己的提交也会更新快照，收起动画期间不把它误判成家人修改。
        finished = true
        if request.deleting {
            store.bookNotice = "已删除这笔记录"
        } else {
            onSave(form.date, request.item)
        }
        dismiss()
    }

    private func useLatest(_ item: Entry) {
        guard latest == item, let date = LedgerDate.date(item.date), let bookId = item.bookId else { return }
        draft = EntryDraft(entry: item, date: date, bookId: bookId)
        form = EntryForm(draft)
        feedback = nil
        checkingDifference = false
    }
}

private struct EntryComparison: View {
    @Environment(\.dismiss) private var dismiss
    let form: EntryForm
    let latest: Entry
    let workspace: LedgerWorkspace
    let useLatest: () -> Void

    var body: some View {
        let differences = EntryChange.differences(form: form, latest: latest, workspace: workspace)
        NavigationStack {
            List {
                if differences.isEmpty {
                    Text("填写内容一致，账本版本已更新。")
                }
                ForEach(differences) { change in
                    Section(change.id) {
                        LabeledContent("我的草稿", value: change.local.isEmpty ? "未填写" : change.local)
                        LabeledContent("账本最新", value: change.latest.isEmpty ? "未填写" : change.latest)
                            .foregroundStyle(LedgerStyle.accent)
                            .listRowBackground(LedgerRowBackground(tone: .blue))
                    }
                }
                Button("使用新版", action: useLatest)
                    .ledgerPrimaryButton().listRowBackground(Color.clear)
                    .accessibilityIdentifier("editor.acceptLatest")
            }
            .ledgerScene().scrollContentBackground(.hidden)
            .navigationTitle("对比修改")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("保留草稿") { dismiss() } }
            }
        }
    }
}
