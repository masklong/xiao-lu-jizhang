import SwiftUI

struct Book: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var month = Date()
    @State private var draft: EntryDraft?
    @State private var removing: Entry?
    @State private var family = false
    @State private var showingStats = false
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    let session: Session

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            if store.hasLoadedEntries {
                ledger(LedgerSummary(entries: store.entries, month: month))
            } else if store.busy {
                ProgressView("正在同步家庭账本")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("账本尚未同步", systemImage: "arrow.triangle.2.circlepath")
                } actions: {
                    Button("重新加载") { Task { await store.refresh() } }
                }
            }
        }
        .foregroundStyle(LedgerStyle.ink)
        .background(LedgerStyle.paper)
        .toolbar(.hidden, for: .navigationBar)
        .task { await store.refresh() }
        .onChange(of: phase) { _, state in
            if state == .active && draft == nil && !family && removing == nil {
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
                showingStats = false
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

    private var titleBar: some View {
        HStack(spacing: 12) {
            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "小鹿记账")
                .font(.title.bold())
            Spacer()
            if store.busy { ProgressView() }
            Button {
                searchFocused = false
                family = true
            } label: {
                Label("家庭信息", systemImage: "person.2.fill")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .background(LedgerStyle.surface, in: Circle())
            }
            .disabled(store.busy)
            .accessibilityIdentifier("book.family")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    private func ledger(_ summary: LedgerSummary) -> some View {
        List {
            Section {
                MonthlyCard(month: $month, summary: summary)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                controls(entryCount: summary.entries.count)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if summary.entries.isEmpty {
                emptyMonth
            } else if showingStats {
                CategoryStatistics(summary: summary)
            } else {
                details(summary.days(matching: query))
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refresh() }
        .safeAreaInset(edge: .bottom) {
            if !searchFocused {
                addButton
            }
        }
    }

    private func controls(entryCount: Int) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 24) {
                tab("明细", stats: false)
                tab("统计", stats: true)
                Spacer()
                if !searching && entryCount > 0 {
                    Text("共 \(entryCount) 笔")
                        .font(.subheadline)
                        .foregroundStyle(LedgerStyle.ink.opacity(0.72))
                        .lineLimit(1)
                }
                if !showingStats {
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
                    .accessibilityIdentifier("book.search")
                }
            }
            if searching {
                TextField("搜索本月分类、备注或记账人", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .padding(12)
                    .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("book.query")
            }
        }
        .buttonStyle(.plain)
    }

    private func tab(_ title: String, stats: Bool) -> some View {
        let selected = showingStats == stats
        return Button {
            showingStats = stats
            closeSearch()
        } label: {
            Text(title)
                .font(.title3.weight(selected ? .bold : .medium))
                .foregroundStyle(selected ? LedgerStyle.ink : .secondary)
                .frame(minWidth: 44, minHeight: 44)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(LedgerStyle.honey).frame(width: 26, height: 4) }
                }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(stats ? "book.stats" : "book.details")
    }

    private func closeSearch() {
        query = ""
        searching = false
        searchFocused = false
    }

    @ViewBuilder private func details(_ days: [LedgerDay]) -> some View {
        if days.isEmpty {
            ContentUnavailableView("没有匹配的明细", systemImage: "magnifyingglass",
                                   description: Text("换个关键词，或查看其他月份"))
                .listRowBackground(Color.clear)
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
                        draft = EntryDraft(entry: entry, date: day)
                    } label: {
                        EntryRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.busy)
                    .accessibilityIdentifier("entry.\(entry.id)")
                    .swipeActions(allowsFullSwipe: false) {
                        Button("删除", role: .destructive) { removing = entry }
                            .disabled(store.busy)
                    }
                }
                .listRowBackground(LedgerStyle.surface)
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

    private var addButton: some View {
        Button {
            let today = Date()
            let date = LedgerDate.monthKey(month) == LedgerDate.monthKey(today) ? today : month
            draft = EntryDraft(entry: nil, date: date)
        } label: {
            Label("记一笔", systemImage: "plus")
                .font(.headline)
                .foregroundStyle(LedgerStyle.forest)
                .padding(.horizontal, 36)
                .frame(minHeight: 56)
                .background(LedgerStyle.honey, in: Capsule())
                .shadow(color: .black.opacity(0.13), radius: 9, y: 4)
        }
        .padding(.vertical, 10)
        .disabled(store.busy)
        .accessibilityIdentifier("book.add")
    }
}

private struct EntryRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: Entry

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: entry.category)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.category).font(.headline)
                    Text([entry.author ?? "", entry.note].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(LedgerStyle.ink.opacity(0.72))
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text((entry.expense ? "−" : "+") + LedgerMoney.display(Decimal(entry.amount)))
                    .font(.headline.monospacedDigit())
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
