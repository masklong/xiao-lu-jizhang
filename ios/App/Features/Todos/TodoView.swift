import SwiftUI

// 首页只显示最近一周及逾期，不跟随账本月份或收支筛选变化。
struct TodoPreview: View {
    @EnvironmentObject private var store: Store
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    let open: (TodoOccurrence) -> Void

    var body: some View {
        TimelineView(.everyMinute) { context in
            let today = LedgerDate.key(context.date)
            let until = LedgerDate.key(Calendar.current.date(byAdding: .day, value: 7, to: context.date) ?? context.date)
            let items = store.displayedTodos.pending(today: today).filter { $0.due <= until }.prefix(3)
            if !items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        Button { open(item) } label: {
                            HStack {
                                TodoCircle()
                                Text(item.plan.spec.title).lineLimit(1)
                                Spacer()
                                if store.retainedEntry(for: item.id) != nil {
                                    Text("已记账").font(.caption).foregroundStyle(LedgerStyle.teal)
                                } else if !hidden, let value = item.plan.spec.expense?.amount {
                                    Text(LedgerMoney.display(Decimal(value))).monospacedDigit().lineLimit(1)
                                }
                                Text(item.dueLabel(today)).font(.caption.bold())
                                    .foregroundStyle(item.due < today ? LedgerStyle.coral : LedgerStyle.teal)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.ledgerPress().transition(.ledgerReveal)
                    }
                }
                .ledgerMotion(.change, value: items.map(\.id))
                .font(.subheadline).padding(.horizontal, 14).ledgerPanel().padding(.top, 10)
            }
        }
    }
}

private extension TodoOccurrence {
    func dueLabel(_ today: String) -> String {
        if due == today { return "今天" }
        if due < today { return "已逾期" }
        return String(due.suffix(5))
    }
}

struct TodoRoute: Identifiable {
    let id = UUID()
    var item: TodoOccurrence?
}

private struct TodoUndo {
    let item: TodoOccurrence
    let result: TodoResult
    let entry: Entry?

    func explanation(hidden: Bool) -> String {
        let title = result.title + " · " + result.due
        guard let entry else { return title + " 将恢复到待处理列表。" }
        let amount = hidden ? "" : " " + LedgerMoney.display(Decimal(entry.amount))
        let change = entry.revision > 1 ? "账目已修改，请核对最新内容。" : ""
        return title + "\n" + change + entry.date + " · " + entry.categoryTitle + amount
            + "\n删除会同步更新收支、关联账户和预算。保留后再次完成将复用该笔账目。"
    }
}

private enum TodoTab: String, CaseIterable {
    case pending = "待处理"
    case history = "已完成"
    case plans = "周期管理"
}

struct TodoView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var reminders = TodoReminders.shared
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var tab = TodoTab.pending
    @State private var editing: TodoPlan?
    @State private var detail: TodoOccurrence?
    @State private var entry: EntryDraft?
    @State private var amounts: [String: String] = [:]
    @State private var receipt: TodoCommand?
    @State private var restoringSkip = false
    @State private var monthOpen = false
    @State private var undoTarget: TodoUndo?
    @State private var removing: TodoPlan?
    @State private var ending: TodoPlan?
    @State private var today = LedgerDate.key(Date())

    private var pages: some View {
        Group {
            if tab == .pending {
                ScrollView {
                    VStack(spacing: 14) {
                        notices
                        TodoBoard(amounts: $amounts, today: today, receipt: $receipt, restoringSkip: restoringSkip,
                                  detail: { detail = $0 }, showHistory: { tab = .history })
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(LedgerStyle.paper)
            } else {
                ScrollViewReader { proxy in
                    List {
                        notices
                        if tab == .history { history(proxy) } else { plans }
                    }
                    .listSectionSpacing(16)
                }
            }
        }
    }

    private var board: some View {
        pages
            .onChange(of: store.todos.handled) { _, done in
                amounts = amounts.filter { !done.contains($0.key) }
            }
            .safeAreaInset(edge: .bottom) {
                if let receipt, tab == .pending {
                    feedback(receipt)
                        .padding(14).ledgerPanel(radius: 18).padding(.horizontal, 18).padding(.bottom, 6)
                        .transition(.ledgerReveal)
                }
            }
            .ledgerMotion(.feedback, value: receipt?.request)
            .sensoryFeedback(.success, trigger: confirmedReceipt) { _, request in request != nil }
            .transaction(value: hidden) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .refreshable { await store.refresh() }
            .safeAreaInset(edge: .top) {
                LedgerSegments(title: "待办视图", choices: TodoTab.allCases, selection: $tab) { $0.rawValue }
                    .padding(.horizontal, 18).padding(.vertical, 6).background(LedgerStyle.paper)
            }
    }

    var body: some View {
        NavigationStack {
            board
                .navigationTitle("生活待办").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }.disabled(store.saving).accessibilityIdentifier("todo.close")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("月度待办", systemImage: "calendar") { monthOpen = true }
                            .disabled(store.busy).accessibilityIdentifier("todo.month")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("新建待办", systemImage: "plus") {
                            editing = TodoPlan(spec: TodoSpec(minute: 540, advance: 0))
                        }.disabled(store.busy).accessibilityIdentifier("todo.add")
                    }
                }
                .interactiveDismissDisabled(store.saving)
                .onChange(of: tab) { _, value in
                    if value != .pending { receipt = nil }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    today = LedgerDate.key(Date())
                }
                .sheet(isPresented: $monthOpen) { TodoMonthView() }
                .confirmationDialog("撤销本次处理？", isPresented: Binding(
                    get: { undoTarget != nil }, set: { if !$0 { undoTarget = nil } }
                ), titleVisibility: .visible, presenting: undoTarget) { target in
                    if target.entry != nil {
                        Button("撤销完成并删除账目", role: .destructive) { undo(target, remove: true) }
                        Button("仅撤销完成，保留账目") { undo(target, remove: false) }
                    } else {
                        Button("恢复为待处理") { undo(target, remove: false) }
                    }
                } message: { target in
                    Text(target.explanation(hidden: hidden))
                }
                .sheet(item: $detail) { item in TodoDetail(item: item) { receipt = $0 } }
                .sheet(item: $editing) { plan in TodoEditor(plan: plan, book: store.currentBook?.id ?? "") }
                .sheet(item: $entry) { draft in
                    EntryEditor(draft: draft, onRemoved: {}) { _, _ in }.reportErrors(store).ledgerSheet()
                }
                .confirmationDialog("删除计划和所有未处理事项？", isPresented: showing($removing),
                                    titleVisibility: .visible, presenting: removing) { plan in
                    Button("删除计划", role: .destructive) { manage(plan, .delete) }
                } message: { _ in Text("保留历史与已记账流水。") }
                .confirmationDialog("结束重复？", isPresented: showing($ending), presenting: ending) { plan in
                    Button("结束重复", role: .destructive) { manage(plan, .end) }
                } message: { _ in Text("之后不再生成新事项，已到期的事项仍可处理。") }
                .reportErrors(store)
        }.ledgerSheet()
    }

    @ViewBuilder private var notices: some View {
        if store.refreshFailed { SyncFailureNotice() }
        if let message = reminders.message(for: store.visit.id) {
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.footnote)
                if reminders.denied, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    Link("打开通知设置", destination: url)
                } else {
                    Button("开启通知") {
                        Task { await reminders.authorize(for: store) }
                    }
                }
            }.padding(14).ledgerPanel()
        }
        if !store.todoState.checks.isEmpty {
            Button("有 \(store.todoState.checks.count) 项结果待核对，点此刷新") {
                Task { await store.refresh() }
            }.foregroundStyle(LedgerStyle.tangerine)
        }
        if let notice = store.todoState.notice {
            Button(notice + "  知道了") { store.todoState.notice = nil }.font(.footnote)
        }
    }

    private func showing(_ value: Binding<TodoPlan?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // 乐观队列只展示同步中，只有实际写入或关联的结果才能触发完成反馈。
    private var confirmedReceipt: String? {
        guard let receipt, receipt.action != .skip,
              store.todos.results.contains(where: { $0.request == receipt.request }) else { return nil }
        return receipt.request
    }

    @ViewBuilder private func feedback(_ command: TodoCommand) -> some View {
        let result = store.todos.results.first { $0.request == command.request }
        let waiting = store.todoState.queue.contains { $0.command.request == command.request }
        if let result {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label(result.action == .skip ? "已跳过本次" : "已完成 · " + result.title,
                          systemImage: result.action == .skip ? "forward.end.circle" : "checkmark.circle.fill")
                        .foregroundStyle(result.action == .skip ? LedgerStyle.secondary : LedgerStyle.mint)
                        .font(.subheadline.bold())
                    Spacer()
                    undoButton(result)
                }
                if let id = result.entryId, let saved = store.snapshot?.entriesByID[id] {
                    let prefix = command.action == .reuse ? "已关联原账目 " : "已记支出 "
                    let label = hidden ? "查看账单" : prefix + LedgerMoney.display(Decimal(saved.amount)) + " · 查看账单"
                    Button { viewEntry(saved) } label: {
                        HStack(spacing: 10) {
                            TodoBillMark(entry: saved)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(saved.categoryTitle).font(.caption.weight(.medium)).foregroundStyle(LedgerStyle.secondary)
                                Text(label).font(.subheadline.monospacedDigit().weight(.semibold))
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(LedgerStyle.paper, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .ledgerPress().accessibilityLabel(label).accessibilityIdentifier("todo.bill")
                    .id(result.request)
                }
                if let plan = store.todos.plans.first(where: { $0.id == result.planId }),
                   let next = plan.pending(today: result.due, handled: store.todos.handled, includePast: false).first {
                    Text("下次到期  " + next.due).font(.footnote)
                }
            }
            .task(id: result.request) {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard receipt?.request == result.request, undoTarget == nil else { return }
                receipt = nil
            }
            .transition(.ledgerReveal)
        } else if waiting {
            Label(command.action == .undo ? "已恢复 · 正在同步" : "正在同步处理结果", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote).foregroundStyle(LedgerStyle.secondary)
        }
    }

    @ViewBuilder private func undoButton(_ result: TodoResult) -> some View {
        if let plan = store.todos.plans.first(where: { $0.id == result.planId }),
           plan.pending(today: result.due, handled: [], includePast: false).first?.due == result.due {
            Button("撤销") {
                undoTarget = TodoUndo(item: TodoOccurrence(plan: plan, due: result.due), result: result,
                                      entry: result.entryId.flatMap { store.snapshot?.entriesByID[$0] })
            }
            .buttonStyle(.borderless).font(.subheadline).disabled(store.busy || store.todoLocked(result.id))
            .accessibilityIdentifier("todo.undo")
        }
    }

    private func undo(_ target: TodoUndo, remove: Bool) {
        var command = target.item.command(.undo)
        command.original = target.result.request
        command.entryId = target.entry?.id
        command.entryRevision = target.entry?.revision
        command.removeEntry = remove
        guard store.stageTodo(command, for: target.item) else {
            store.error = "这期待办已更新，请重新核对。"
            return
        }
        restoringSkip = target.result.action == .skip
        tab = .pending
        receipt = command
    }

    @ViewBuilder private func history(_ proxy: ScrollViewProxy) -> some View {
        if store.displayedTodos.results.isEmpty { empty("暂无完成记录", "完成或跳过的事项会显示在这里。") }
        ForEach(store.displayedTodos.results) { result in
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(result.title).font(.headline)
                        Spacer()
                        undoButton(result)
                    }
                    Text("到期日 " + result.due)
                    if store.todoState.queue.contains(where: { $0.command.request == result.request }) {
                        Text("正在同步").foregroundStyle(LedgerStyle.secondary)
                    } else {
                        let verb = result.action == .skip ? "跳过" : "完成"
                        let time = Date(timeIntervalSince1970: TimeInterval(result.finishedAt))
                        Text("\(result.author) 于 \(time.formatted(date: .numeric, time: .shortened)) \(verb)")
                    }
                }.font(.subheadline)
                if let id = result.entryId {
                    if let saved = store.snapshot?.entriesByID[id] {
                        EntryRow(entry: saved, account: store.accounts.first { $0.id == saved.accountId }?.displayName,
                                 hidden: hidden, revealDetail: { proxy.scrollTo(saved.id, anchor: .top) }) { viewEntry(saved) }
                            .id(saved.id)
                    } else { Text("关联账目已删除").foregroundStyle(LedgerStyle.secondary) }
                }
            }
        }
    }

    private func viewEntry(_ saved: Entry) {
        guard let date = LedgerDate.date(saved.date), let book = saved.bookId else { return }
        entry = EntryDraft(entry: saved, date: date, bookId: book)
    }

    @ViewBuilder private var plans: some View {
        let values = store.todos.plans.filter { $0.spec.unit != .once }
        if values.isEmpty { empty("暂无重复计划", "新建待办时可选择每周、每月、每季度等周期。") }
        ForEach(values) { plan in
            let ended = plan.state == .ended || (plan.spec.end ?? "9999-12-31") < today
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(plan.spec.title).font(.headline)
                    Text(plan.spec.frequency + " · " + plan.spec.start + " 起").font(.subheadline)
                    if ended { Label("已结束", systemImage: "stop.circle").foregroundStyle(LedgerStyle.secondary) }
                    else if plan.state == .paused {
                        Label("已暂停", systemImage: "pause.circle.fill").foregroundStyle(LedgerStyle.tangerine)
                    } else if let next = plan.pending(today: today, handled: store.todos.handled, includePast: false).first {
                        Text("下次到期  " + next.due).font(.footnote).foregroundStyle(LedgerStyle.teal)
                    }
                }
                Spacer()
                Menu {
                    if !ended {
                        if plan.state == .active {
                            Button("编辑计划") { editing = plan }
                            Button("暂停重复") { manage(plan, .pause) }
                        } else {
                            Button("恢复重复") { manage(plan, .resume) }
                        }
                        Button("结束重复") { ending = plan }
                    }
                    Button("删除计划", role: .destructive) { removing = plan }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }.accessibilityLabel("管理" + plan.spec.title).disabled(store.busy)
            }
            .opacity(plan.state == .paused ? 0.72 : 1)
            .ledgerMotion(.change, value: plan.state)
        }
    }

    private func manage(_ plan: TodoPlan, _ action: TodoCommand.Action) {
        Task {
            await store.runSaving {
                try await store.submitTodo(TodoCommand(action: action, id: plan.id), revision: plan.revision)
            }
        }
    }

    private func empty(_ title: String, _ message: String) -> some View {
        LedgerEmptyState(symbol: "checklist", title: title, message: message)
            .frame(maxWidth: .infinity).padding(.vertical, 48).listRowBackground(Color.clear)
    }
}

// 通知只携带定位信息。打开时按当前空间和最新计划还原期次，不能使用锁屏上的旧值记账。
struct TodoNavigation: ViewModifier {
    @EnvironmentObject private var store: Store
    @ObservedObject private var reminders = TodoReminders.shared
    @Environment(\.scenePhase) private var phase
    @Binding var route: TodoRoute?
    let blocked: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: $route) { target in
                if let item = target.item {
                    TodoDetail(item: item) { command in
                        switch command.action {
                        case .reuse: store.bookNotice = "已完成并保留原账目。"
                        case .record: store.bookNotice = "已完成并记账，可在待办历史中查看。"
                        case .skip: store.bookNotice = "已跳过本次。"
                        case .delete: store.bookNotice = "待办计划已删除。"
                        default: store.bookNotice = "待办已完成。"
                        }
                    }
                } else {
                    TodoView()
                }
            }
            .onChange(of: available, initial: true) { _, id in
                if let id { open(id) }
            }
    }

    private var available: String? {
        guard phase == .active, !store.busy, !blocked, route == nil,
              let id = reminders.destination, let space = store.reminderSpace else { return nil }
        // 上次打开的云端空间断网时，本机提醒仍可直接进入独立账本。
        return store.hasLoadedEntries || store.todoState.standalone != nil || !id.hasPrefix("todo/" + space + "/") ? id : nil
    }

    private func open(_ id: String) {
        guard let space = store.reminderSpace else { return }
        let parts = id.split(separator: "/").map(String.init)
        guard parts.count == 4, TodoSpec.validDay(parts[3]) else { reminders.destination = nil; return }
        if parts[1] != space {
            Task {
                await store.run {
                    do {
                        guard reminders.destination == id else { return }
                        try await store.followReminder(parts[1])
                        // 跨家庭需要先读取成员列表，期间新页面的首次刷新可能因互斥而跳过。
                        if store.session != nil { try await store.loadFamily() }
                        if !store.allows(.todos) { reminders.destination = nil; return }
                        if !store.hasLoadedEntries { try await store.syncWorkspace() }
                    } catch {
                        if reminders.destination == id { reminders.destination = nil }
                        throw error
                    }
                }
            }
            return
        }
        reminders.destination = nil
        guard store.allows(.todos) else { return }
        let todos = store.todos
        let item = todos.plans.first { $0.id == parts[2] }?
            .pending(today: parts[3], handled: todos.handled, includePast: false).first { $0.due == parts[3] }
        route = TodoRoute(item: item)
    }
}
