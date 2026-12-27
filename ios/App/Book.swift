import SwiftUI

struct Book: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var month = Date()
    @State private var draft: EntryDraft?
    @State private var removing: Entry?
    @State private var family = false
    @State private var managingBooks = false
    @State private var tab = LedgerTab.details
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    let session: Session

    var body: some View {
        Group {
            if store.hasLoadedEntries {
                tabContent
            } else if store.busy {
                ProgressView("正在同步家庭账本")
            } else {
                ContentUnavailableView {
                    Label("账本尚未同步", systemImage: "arrow.triangle.2.circlepath")
                } actions: {
                    Button("重新加载") { Task { await store.refresh() } }
                        .ledgerPrimaryButton()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ledgerBars {
            titleBar
        } dock: {
            if store.hasLoadedEntries && !searchFocused {
                LedgerNavigation(tab: $tab, add: startEntry)
            }
        }
        .foregroundStyle(LedgerStyle.ink)
        .ledgerScene()
        .toolbar(.hidden, for: .navigationBar)
        .task { await store.refresh() }
        .onChange(of: tab) { _, _ in closeSearch() }
        .onChange(of: store.currentBook?.id) { _, _ in closeSearch() }
        .sheet(isPresented: $managingBooks) {
            BookManager(month: month).reportErrors(store)
        }
        .onChange(of: phase) { _, state in
            // 回到前台重新确认成员权限。编辑器持有独立草稿，提交时仍使用打开时的修订号。
            if state == .active && !family {
                Task { await store.refresh() }
            }
        }
        .sheet(isPresented: $family, onDismiss: {
            // 移除家庭成员会更新相关流水的署名与版本。
            if store.session != nil { Task { await store.refresh() } }
        }) { FamilyView(session: session) }
        .sheet(item: $draft) { draft in
            EntryEditor(draft: draft) { newMonth in
                month = newMonth
                tab = .details
                closeSearch()
            }
            .reportErrors(store)
        }
        .confirmationDialog("删除后，全家都将看不到这笔记录", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("确认删除", role: .destructive) {
                Task { await store.run { try await store.change(item, method: "DELETE") } }
            }
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .details: ledger(LedgerSummary(entries: store.entries, month: month))
        case .analysis: AnalysisView(month: $month)
        case .budget: BudgetView(month: $month)
        case .assets: AssetView()
        }
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            Text(tab.title)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if store.busy { ProgressView().controlSize(.small) }
            LedgerGlassGroup {
                HStack(spacing: 9) {
                    if let book = store.currentBook {
                        Button {
                            searchFocused = false
                            managingBooks = true
                        } label: {
                            HStack(spacing: 7) {
                                if !typeSize.isAccessibilitySize {
                                    Image(systemName: book.icon).foregroundStyle(LedgerStyle.accent)
                                }
                                Text(book.name).lineLimit(1).minimumScaleFactor(0.62)
                                Image(systemName: "chevron.down").font(.caption2.bold())
                                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .ledgerGlass(in: Capsule())
                        .accessibilityLabel("账本管理，" + book.name)
                        .accessibilityIdentifier("book.manage")
                    }
                    Button {
                        searchFocused = false
                        family = true
                    } label: {
                        Label("家庭信息", systemImage: "person.2.fill")
                            .labelStyle(.iconOnly)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .ledgerGlass(in: Circle())
                    .accessibilityIdentifier("book.family")
                }
                .disabled(store.busy)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
    }

    private func ledger(_ summary: LedgerSummary) -> some View {
        List {
            Section {
                MonthlyCard(month: $month, summary: summary, compact: searchFocused)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if !searchFocused, let plan = store.budgets.first(where: { $0.period == LedgerDate.monthKey(month) && $0.category.isEmpty }) {
                Section {
                    budgetLink(plan, spent: summary.spent)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            Section {
                LedgerGlassGroup {
                    controls(entryCount: summary.entries.count)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if summary.entries.isEmpty {
                emptyMonth
            } else {
                details(summary.days(matching: query))
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(10)
        .contentMargins(.top, 12, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refresh() }
    }

    private func budgetLink(_ plan: LedgerBudget, spent: Decimal) -> some View {
        let remaining = Decimal(plan.amount) - spent
        return Button {
            tab = .budget
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.pie.fill")
                    .foregroundStyle(remaining < 0 ? Color.orange : LedgerStyle.accent)
                Text(remaining < 0 ? "超出月预算" : "月预算剩余")
                Spacer(minLength: 0)
                Text(LedgerMoney.display(abs(remaining)))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                Image(systemName: "chevron.right").font(.caption)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .ledgerGlass(in: Capsule())
        .accessibilityIdentifier("book.budgetLink")
    }

    private func controls(entryCount: Int) -> some View {
        HStack(spacing: 10) {
            if searching {
                TextField("搜索分类、备注或记账人", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .padding(12)
                    .ledgerGlass(in: Capsule(), interactive: false)
                    .accessibilityIdentifier("book.query")
            } else {
                Text("收支明细").font(.headline)
                Text("共 \(entryCount) 笔")
                    .font(.subheadline)
                    .foregroundStyle(LedgerStyle.ink.opacity(0.7))
                Spacer()
            }
            Button {
                if searching {
                    closeSearch()
                } else {
                    searching = true
                    searchFocused = true
                }
            } label: {
                Label(searching ? "关闭搜索" : "搜索明细", systemImage: searching ? "xmark" : "magnifyingglass")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ledgerGlass(in: Circle())
            .accessibilityIdentifier("book.search")
        }
    }

    private func closeSearch() {
        query = ""
        searching = false
        searchFocused = false
    }

    @ViewBuilder private func details(_ days: [LedgerDay]) -> some View {
        if days.isEmpty {
            // 紧凑提示放到搜索栏下方，保留键盘弹出时的可读空间。
            VStack(alignment: .leading, spacing: 5) {
                Text("没有匹配的明细").font(.headline)
                Text("换个关键词，或查看其他月份").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .listRowBackground(LedgerRowBackground())
        }
        ForEach(days) { day in
            Section {
                ForEach(day.entries) { entry in
                    Button {
                        searchFocused = false
                        // 不用当前月份回填无法解析的日期，避免编辑备注时改错记账日。
                        guard let day = LedgerDate.date(entry.date) else {
                            store.error = "无法读取这笔记录的记账日，请刷新后重试"
                            return
                        }
                        guard let bookID = entry.bookId else { return }
                        draft = EntryDraft(entry: entry, date: day, bookId: bookID)
                    } label: {
                        EntryRow(entry: entry, account: store.accounts.first(where: { $0.id == entry.accountId })?.name)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.busy)
                    .accessibilityIdentifier("entry.\(entry.id)")
                    .swipeActions(allowsFullSwipe: false) {
                        Button("删除", role: .destructive) { removing = entry }
                            .disabled(store.busy)
                    }
                }
                .listRowBackground(LedgerRowBackground())
            } header: {
                Text(LedgerDate.dayTitle(day.id))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(LedgerStyle.ink.opacity(0.72))
                    .listRowInsets(EdgeInsets(top: 3, leading: 2, bottom: 8, trailing: 2))
            }
        }
    }

    private var emptyMonth: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 34))
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 76, height: 76)
                .background(LedgerStyle.accent.opacity(0.08), in: Circle())
            Text("这个月还没有记录").font(.headline)
            Text("记下第一笔收支，和家人一起看")
                .font(.subheadline)
                .foregroundStyle(LedgerStyle.ink.opacity(0.72))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .listRowBackground(Color.clear)
    }

    private func startEntry() {
        guard let book = store.currentBook else { return }
        let today = Date()
        let date = LedgerDate.monthKey(month) == LedgerDate.monthKey(today) ? today : month
        draft = EntryDraft(entry: nil, date: date, bookId: book.id)
    }
}

private struct EntryRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: Entry
    let account: String?

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: entry.category)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.category).font(.body.weight(.semibold))
                    Text([entry.author ?? "", account ?? "", entry.note].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(LedgerStyle.ink.opacity(0.72))
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text((entry.expense ? "−" : "+") + LedgerMoney.display(Decimal(entry.amount)))
                    .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
                    .foregroundStyle(entry.expense ? LedgerStyle.ink : LedgerStyle.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .layoutPriority(1)
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
