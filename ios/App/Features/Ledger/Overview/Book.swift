import SwiftUI

struct Book: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var month = Date()
    @State private var monthlyReport: ReportDetail?
    @State private var draft: EntryDraft?
    @State private var removing: Entry?
    @State private var family = false
    @State private var todoRoute: TodoRoute?
    @State private var managingBooks = false
    @State private var tab = LedgerTab.details
    @State private var searching = false
    @State private var query = ""
    @State private var allMonths = false
    @State private var scope = EntryScope.all
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AccessibilityFocusState private var bookFocused: Bool
    @State private var searchFocused = false
    @State private var composing = false
    @State private var pendingRemoval: EntrySubmission?
    @State private var returnedFromRemoval = false
    @State private var receipt: LedgerReceipt?
    @State private var pendingReceipt: LedgerReceipt?
    @State private var startedRead = false
    @State private var openedVisit: UUID?

    // 首次任务启动前处于等待态，避免先闪出一次失败提示。后台刷新保留当前页面。
    private enum ReadState { case waiting, slow, ready, retry }

    private var readState: ReadState {
        if store.hasLoadedEntries { return .ready }
        if store.busy { return store.slowOperation ? .slow : .waiting }
        return startedRead || store.initialCancelled ? .retry : .waiting
    }

    var body: some View {
        ZStack {
            switch readState {
            case .ready:
                ZStack { tabContent }
                    .ledgerMotion(.feedback, value: tab)
            case .waiting:
                Color.clear
            case .slow:
                VStack(spacing: 12) {
                    ProgressView("仍在读取账本…")
                    if store.initialRead != nil {
                        Button("取消读取", action: store.cancelInitialRead)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("book.cancelRead")
                    }
                }
            case .retry:
                VStack(spacing: 18) {
                    LedgerEmptyState(symbol: "arrow.triangle.2.circlepath",
                                     title: store.initialCancelled ? "已取消读取" : store.readTitle,
                                     message: store.initialCancelled ? "准备好后可以重新加载。" : store.readGuidance)
                    Button("重新加载") { Task { await store.refresh() } }
                        .ledgerPrimaryButton().accessibilityIdentifier("book.reload")
                    if store.session != nil {
                        Button("打开本机账本") {
                            Task { await store.run { try await store.useLocal() } }
                        }
                        .frame(minHeight: 44).accessibilityIdentifier("book.local")
                    }
                }
                .padding(24)
            }
        }
        .ledgerMotion(.feedback, value: readState)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                titleBar
                VStack(spacing: 0) { notices }
                    // 提醒下方是可连续点按的月份栏。用户主动收起时立即交还点击位置。
                    .ledgerMotion(.change, value: noticeState)
                    .transaction(value: store.showRecoveryReminder) { transaction in
                        if !store.showRecoveryReminder { transaction.disablesAnimations = true }
                    }
            }
            .background(LedgerStyle.paper)
        }
        .overlay(alignment: .bottom) {
            LedgerConfirmation(receipt: $receipt, identifier: "book.saved")
                .sensoryFeedback(.success, trigger: receipt?.id) { _, new in new != nil }
        }
        .modifier(BookLanding(flight: receipt?.flight, hidden: hidden))
        .onChange(of: draft != nil || family || managingBooks) { _, covered in
            if covered { receipt = nil }
        }
        .onChange(of: hidden) { _, _ in
            receipt = nil
            pendingReceipt = nil
        }
        .modifier(LedgerNavigation(tab: $tab, visible: store.hasLoadedEntries && !searchFocused,
                                   add: { startEntry() }, todos: { todoRoute = TodoRoute() }))
        .foregroundStyle(LedgerStyle.ink)
        .ledgerScene()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await Task.yield()
            let visit = store.visit.id
            openedVisit = visit
            // 从设置切换空间时，旧弹层和新首页的生命周期会短暂重叠。
            while store.busy {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard !Task.isCancelled, visit == store.visit.id else { return }
            startedRead = true
            if !store.initialCancelled, store.snapshot == nil { await store.refresh() }
        }
        .onChange(of: tab) { _, new in
            if new != .details {
                closeSearch()
                receipt = nil
            }
        }
        .onChange(of: query) { _, term in
            if term.trimmed.isEmpty { allMonths = false }
        }
        .onChange(of: store.currentBook?.id) { _, _ in
            receipt = nil
            resetFilters()
        }
        .modifier(TodoNavigation(route: $todoRoute, blocked: managingBooks || family || draft != nil))
        .sheet(isPresented: $managingBooks) {
            BookManager(month: month).reportErrors(store).ledgerSheet()
        }
        .onChange(of: phase) { _, state in
            // 编辑器保留原草稿与修订号，回前台只更新外部数据。
            if state == .active && !family && !store.initialCancelled { Task { await store.refresh() } }
        }
        .sheet(isPresented: $family, onDismiss: {
            Task {
                guard openedVisit == store.visit.id, !store.initialCancelled else { return }
                await store.refresh()
            }
        }) {
            if let session = store.session { FamilyView(session: session).ledgerSheet() }
            else if store.isLocal { LocalSettings().ledgerSheet() }
        }
        .sheet(item: $monthlyReport) { ReportEntries(detail: $0).ledgerSheet() }
        .sheet(item: $draft, onDismiss: {
            // 等编辑器离场再显示并播报，完整保留两秒阅读时间。
            if let pendingReceipt {
                receipt = pendingReceipt
                self.pendingReceipt = nil
            }
            if returnedFromRemoval {
                bookFocused = !searching
                returnedFromRemoval = false
            }
        }) { draft in
            EntryEditor(draft: draft, onRemoved: { returnedFromRemoval = true }) { date, item in
                // 编辑后继续核对原搜索结果。新建或移到其他账本时直接展示落账位置。
                if draft.entry == nil || draft.entry?.bookId != item.bookId {
                    month = date
                    resetFilters()
                } else if !searching && scope == .all {
                    month = date
                }
                tab = .details
                let amount = hidden ? "" : LedgerMoney.display(Decimal(item.amount))
                let action = draft.entry == nil ? "已记" : "已更新"
                let message = action + (item.expense ? "支出 " : "收入 ") + amount
                let flight = EntryFlight(category: item.category, expense: item.expense)
                pendingReceipt = LedgerReceipt(message: message, flight: draft.entry == nil ? flight : nil)
            }
            .reportErrors(store)
            .ledgerSheet()
        }
        .confirmationDialog(removing?.deletionMessage(accounts: store.accounts, hidden: hidden) ?? "", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("确认删除", role: .destructive) {
                remove(item)
            }
        }
    }

    private enum NoticeState: Equatable {
        case removal(EntrySubmission), offline, message(String), session, none
    }

    private var noticeState: NoticeState {
        if let pendingRemoval { return .removal(pendingRemoval) }
        if store.refreshFailed { return .offline }
        if let message = store.bookNotice, draft == nil, !family, !managingBooks { return .message(message) }
        let remind = store.hasLoadedEntries && tab == .details && store.showRecoveryReminder
        if !searching && (store.needsCredentialSave || remind) { return .session }
        return .none
    }

    @ViewBuilder private var notices: some View {
        switch noticeState {
        case .removal(let request):
            notice("删除结果未确认", action: "核对这笔", id: "verifyRemoval") {
                Task {
                    await store.run {
                        let result = try await request.check(in: store)
                        resolveRemoval(result, request: request)
                    }
                }
            }
        case .offline:
            SyncFailureNotice()
        case .message(let message):
            notice(message, action: "知道了", id: "notice") { store.bookNotice = nil }
                .task(id: message) {
                    AccessibilityNotification.Announcement(message).post()
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                    if store.bookNotice == message { store.bookNotice = nil }
                }
        case .session:
            SessionNotice { family = true }
                .padding(.bottom, 6)
        case .none:
            EmptyView()
        }
    }

    private func notice(_ message: String, action: String, id: String, perform: @escaping () -> Void) -> some View {
        HStack {
            Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(action, action: perform)
                .font(.subheadline.bold()).frame(minHeight: 44)
                .disabled(store.busy).accessibilityIdentifier("book." + id)
        }
        .padding(.horizontal, 18)
    }

    private func remove(_ item: Entry) {
        Task {
            await store.runSaving {
                let request = EntrySubmission(item: item, deleting: true)
                resolveRemoval(try await request.submit(in: store), request: request)
            }
        }
    }

    private func resolveRemoval(_ result: EntrySubmission.Outcome, request: EntrySubmission) {
        pendingRemoval = nil
        switch result {
        case .confirmed: store.bookNotice = "这笔记录已移除"
        case .conflict: edit(request.item)
        case .unchanged, .missing, .retired: store.bookNotice = "这笔记录仍在账本中"
        case .pending(let submission): pendingRemoval = submission
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .details:
            ScrollViewReader { proxy in ledger(store.monthlySummary(month), proxy: proxy) }
        case .analysis: AnalysisView(month: $month) { expense, date in
            startEntry(expense: expense, date: date)
        }
        case .budget: BudgetView(month: $month)
        case .assets: AssetView()
        }
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(LedgerStyle.secondary)
                    EntrySearch(query: $query, focused: $searchFocused, composing: $composing)
                        .frame(height: 44)
                    if !query.isEmpty && !composing {
                        Button { query = "" } label: {
                            Label("清空搜索", systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        }
                        .accessibilityIdentifier("book.clear")
                    }
                }
                .padding(.leading, 14)
                .frame(minHeight: 44).ledgerPanel(radius: 22)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                Button("取消") { closeSearch() }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("book.search")
            } else {
                if tab != .details || store.currentBook == nil {
                    Text(store.hasLoadedEntries ? tab.title : "小鹿记账")
                        .ledgerReplacement(tab)
                        .font(typeSize.isAccessibilitySize ? .headline : .largeTitle.bold())
                        .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                }
                if tab != .assets, let book = store.currentBook {
                    Button { managingBooks = true } label: {
                        HStack(spacing: 7) {
                            if tab != .details && !typeSize.isAccessibilitySize {
                                Image(systemName: book.icon)
                                    .ledgerSymbol(book.icon)
                                    .font(.system(size: tab == .details ? 16 : 14, weight: .semibold))
                                    .foregroundStyle(LedgerStyle.accent)
                            }
                            Text(book.name).font(tab == .details && !typeSize.isAccessibilitySize ? .title.bold() : .subheadline.weight(.semibold))
                                .ledgerReplacement(book.name)
                                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.72)
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .contextMenu {
                        Button("管理账本", systemImage: "books.vertical") { managingBooks = true }
                    } preview: {
                        Text(book.name).font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .frame(width: 240).fixedSize(horizontal: false, vertical: true)
                            .padding(22).background(LedgerStyle.surface)
                    }
                    .accessibilityFocused($bookFocused)
                    .accessibilityLabel("账本管理，" + book.name)
                    .accessibilityIdentifier("book.manage")
                }
                if tab == .details { Spacer(minLength: 0) }
                if store.hasLoadedEntries && store.slowOperation { ProgressView().controlSize(.small) }
                if tab == .details && !store.entries.isEmpty {
                    Button {
                        searching = true
                        searchFocused = true
                    } label: {
                        Label("搜索明细", systemImage: "magnifyingglass")
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                            .background { LedgerGlass(shape: Circle()) }
                    }
                    .accessibilityIdentifier("book.search")
                }
                Button { family = true } label: {
                    Label(store.settingsTitle, systemImage: store.settingsSymbol)
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        .background { LedgerGlass(shape: Circle()) }
                }
                .accessibilityIdentifier("book.family")
            }
        }
        .ledgerPress()
        .ledgerMotion(.feedback, value: searching)
        .ledgerMotion(.feedback, value: store.slowOperation)
        .font(.body.weight(.medium))
        .disabled(store.busy && !searching)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(LedgerStyle.paper.ignoresSafeArea(edges: .top))
    }

    private func ledger(_ summary: LedgerSummary, proxy: ScrollViewProxy) -> some View {
        let accounts = Dictionary(uniqueKeysWithValues: store.accounts.map { ($0.id, $0.displayName) })
        let monthly = summary.days(matching: query, scope: scope, accounts: accounts)
        let expanded = allMonths && !query.trimmed.isEmpty
        let match = EntryMatch(term: query, scope: scope, accounts: accounts)
        let days = expanded ? match.days(in: store.entries) : monthly
        let canExpand = !expanded && !composing && !match.term.isEmpty && monthly.isEmpty
            && store.entries.contains(where: match.includes)
        let filtered = !query.trimmed.isEmpty || scope != .all
        let count = filtered ? days.reduce(0) { $0 + $1.entries.count } : summary.entryCount
        let result = SearchResultAnnouncement(book: store.currentBook?.name ?? "", month: expanded ? "全部月份" : LedgerDate.monthTitle(month),
                                              scope: scope, count: count, term: query, composing: composing)
        return List {
            Section {
                if expanded {
                    HStack {
                        Text("本账本 · 全部月份").font(.headline)
                        Spacer()
                        Button("返回当月") { allMonths = false }
                            .frame(minHeight: 44).accessibilityIdentifier("book.oneMonth")
                    }
                    .buttonStyle(.borderless)
                } else {
                    MonthlyCard(month: $month, summary: summary, compact: searching, report: $monthlyReport) { managingBooks = true }
                        .ledgerMotion(.change, value: searching)
                }
                if !searching, !store.todos.plans.isEmpty {
                    TodoPreview { todoRoute = TodoRoute(item: $0) }
                }
                if !searching, let plan = store.budgets.first(where: { $0.period == summary.monthKey && $0.category.isEmpty }) {
                    budgetLink(plan, spent: summary.spent).padding(.top, 10)
                }
                if summary.entryCount > 0 || filtered {
                    controls(result: result, filtered: filtered).padding(.top, 6)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            if days.isEmpty {
                emptyState(filtered: filtered, canExpand: canExpand)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            ForEach(days) { day in
                Section {
                    ForEach(day.entries) { entry in
                        EntryRow(entry: entry, account: entry.accountId.flatMap { accounts[$0] }, hidden: hidden,
                                 revealDetail: {
                                     // 主动查看整笔时收起回执，让新展开的份额露出底栏。
                                     receipt = nil
                                     proxy.scrollTo(entry.id, anchor: .top)
                                 }) { edit(entry) }
                        .id(entry.id)
                        .disabled(store.busy)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            if store.allows(.write) {
                                Button("再记一笔", systemImage: "plus.square.on.square") { repeatEntry(entry) }
                                    .tint(LedgerStyle.accent)
                                    .accessibilityIdentifier("book.repeat")
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            if store.canEdit(entry) {
                                Button("删除", role: .destructive) { removing = entry }
                                    .disabled(store.busy || pendingRemoval != nil)
                            }
                        }
                    }
                    .listRowBackground(LedgerRowBackground())
                    .listRowSeparator(.hidden)
                } header: {
                    dayHeader(day)
                        .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 8, trailing: 2))
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityHidden(monthlyReport != nil)
        .listSectionSpacing(9)
        .contentMargins(.horizontal, 18, for: .scrollContent)
        .contentMargins(.top, 4, for: .scrollContent)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refresh() }
        .task(id: result) {
            guard voiceOver, searching || filtered, !result.composing else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            AccessibilityNotification.Announcement(result.text).post()
        }
    }

    private func budgetLink(_ plan: LedgerBudget, spent: Decimal) -> some View {
        let remaining = Decimal(plan.amount) - spent
        return Button { tab = .budget } label: {
            HStack(spacing: 10) {
                Image(systemName: "chart.pie.fill")
                    .foregroundStyle(remaining < 0 ? LedgerStyle.coral : LedgerStyle.accent)
                Text(remaining < 0 ? "超出月预算" : "月预算剩余")
                    .ledgerReplacement(remaining < 0)
                Spacer()
                Text(hidden ? "••••" : LedgerMoney.display(abs(remaining)))
                    .ledgerNumber(hidden ? nil : remaining)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(LedgerStyle.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).frame(minHeight: 50)
            .background { LedgerPaper(tone: .peach, radius: 22, raised: false) }
        }
        .ledgerPress()
        .accessibilityIdentifier("book.budgetLink")
    }

    private func controls(result: SearchResultAnnouncement, filtered: Bool) -> some View {
        HStack(spacing: 8) {
            Text(filtered ? "筛选结果" : "收支明细").font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(result.count) 笔").font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                .monospacedDigit().ledgerNumber(Decimal(result.count))
                .accessibilityLabel(result.text)
                .accessibilityIdentifier("book.count")
            Spacer(minLength: 2)
            Menu {
                Picker("收支类型", selection: $scope) {
                    ForEach(EntryScope.allCases, id: \.self) { Text($0.rawValue) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(scope.rawValue).ledgerReplacement(scope)
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(scope == .all ? LedgerStyle.secondary : LedgerStyle.accent)
                .padding(.horizontal, 12)
                .frame(minWidth: 52, minHeight: 36)
                .background { LedgerPaper(radius: 18, raised: false) }
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("book.filter")
        }
        .padding(.horizontal, 2)
    }

    private func dayHeader(_ day: LedgerDay) -> some View {
        let title = Text(allMonths ? day.id : LedgerDate.dayTitle(day.id)).font(.subheadline.weight(.semibold))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title.fixedSize()
                Spacer(minLength: 0)
                HStack(spacing: 10) { dailyTotals(day) }.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                title
                dailyTotals(day)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(.caption.monospacedDigit())
        .textCase(nil)
        .foregroundStyle(LedgerStyle.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func dailyTotals(_ day: LedgerDay) -> some View {
        if day.spent > 0 {
            Text(hidden ? "支 ••••" : "支 " + LedgerMoney.display(day.spent))
                .ledgerNumber(hidden ? nil : day.spent)
                .accessibilityLabel(hidden ? "支出，金额已隐藏" : "支出，" + LedgerMoney.display(day.spent))
        }
        if day.income > 0 {
            Text(hidden ? "收 ••••" : "收 " + LedgerMoney.display(day.income))
                .ledgerNumber(hidden ? nil : day.income)
                .accessibilityLabel(hidden ? "收入，金额已隐藏" : "收入，" + LedgerMoney.display(day.income))
        }
    }

    private func emptyState(filtered: Bool, canExpand: Bool) -> some View {
        VStack(spacing: 8) {
            if filtered {
                if canExpand {
                    Button("查看本账本其他月份的结果") { allMonths = true }
                        .frame(minHeight: 44).accessibilityIdentifier("book.allMonths")
                } else {
                    LedgerEmptyState(symbol: "magnifyingglass", title: "没有匹配的明细",
                                     message: query.trimmed.isEmpty ? "这个月没有这类收支。" : "试试其他关键词，或清除筛选。")
                }
                Button("清除筛选") { resetFilters() }
                    .frame(minHeight: 44).accessibilityIdentifier("book.reset")
            } else if let key = store.entries.first?.date, let recent = LedgerDate.date(key) {
                LedgerEmptyState(symbol: "calendar", title: "这个月还没有记录", message: "可以补记一笔，或看看最近有记录的月份。")
                Button("查看" + LedgerDate.monthTitle(recent)) { month = recent }
                    .frame(minHeight: 44).accessibilityIdentifier("book.latest")
            } else {
                LedgerEmptyState(symbol: "book.closed", title: "还没有收支记录", message: "从一笔日常开销开始。")
                if store.allows(.write) {
                    Button("记一笔") { startEntry() }
                        .ledgerPrimaryButton().disabled(store.busy).accessibilityIdentifier("book.firstEntry")
                }
            }
        }
        .buttonStyle(.borderless)
        .font(.headline)
        .foregroundStyle(LedgerStyle.accent)
        .padding(.vertical, searching ? 0 : 18)
    }

    private func closeSearch() {
        allMonths = false
        query = ""
        searching = false
        composing = false
        searchFocused = false
    }

    private func resetFilters() {
        closeSearch()
        scope = .all
    }

    private func repeatEntry(_ entry: Entry) {
        guard let book = store.currentBook, store.snapshot?.entriesByID[entry.id] == entry else { return }
        searchFocused = false
        draft = EntryDraft.repeating(entry, in: book, accounts: store.accounts)
    }

    private func startEntry(expense: Bool? = nil, date: Date? = nil) {
        guard let book = store.currentBook else { return }
        let today = Date()
        let defaultDate = LedgerDate.monthKey(month) == LedgerDate.monthKey(today) ? today : month
        draft = EntryDraft(entry: nil, date: date ?? defaultDate, bookId: book.id, newExpense: expense ?? (tab != .details || scope != .income))
    }

    private func edit(_ item: Entry) {
        searchFocused = false
        guard let day = LedgerDate.date(item.date), let bookID = item.bookId else {
            store.error = "无法读取这笔记录的记账日或账本，请刷新后重试"
            return
        }
        draft = EntryDraft(entry: item, date: day, bookId: bookID)
    }
}
