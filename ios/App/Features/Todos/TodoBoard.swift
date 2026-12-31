import SwiftUI

// 一块纸面协调所有飞行，期次是视觉身份，请求编号区分撤销、失败恢复和再次完成。
struct TodoBoard: View {
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var size
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @Namespace private var focus
    @State private var selected: String?
    @State private var expanded: String?
    @Binding var amounts: [String: String]
    @State private var marks: [String: CGRect] = [:]
    @State private var flights: [TodoFlight] = []
    @State private var departing: [String: TodoOccurrence] = [:]
    @FocusState private var typing: String?
    let today: String
    @Binding var receipt: TodoCommand?
    let restoringSkip: Bool
    let detail: (TodoOccurrence) -> Void
    let showHistory: () -> Void

    var body: some View {
        let todos = store.displayedTodos
        let pending = todos.pending(today: today)
        let items = rows(pending, handled: todos.handled)
        let stats = TodoSummary(todos: todos, period: today, entries: store.snapshot?.entriesByID ?? [:])
        let moving = flights.filter { !$0.reverse && $0.item.due == today && todos.handled.contains($0.item.id) }
        let count = max(0, stats.history.count - moving.count)
        let skipped = max(0, stats.skipped - moving.filter(\.skipped).count)
        let active = selected.flatMap { id in pending.first { $0.id == id }?.id } ?? pending.first { $0.due <= today }?.id
        VStack(alignment: .leading, spacing: 6) {
            if stats.total > 0 {
                TodoMeter(total: stats.total, count: count, skipped: skipped,
                          celebrate: receipt?.due == today && receipt?.action != .undo, showHistory: showHistory)
                if stats.pending.isEmpty && stats.total == count && !stats.paid.isEmpty {
                    Text(paidLabel(stats)).font(.footnote).foregroundStyle(LedgerStyle.secondary)
                        .padding(.horizontal, 12)
                }
            }
            if items.isEmpty && stats.total == 0 {
                LedgerEmptyState(symbol: "checklist", title: "暂无待处理事项",
                                 message: "点右上角加号，设置缴费或生活提醒。")
                    .frame(maxWidth: .infinity).padding(.vertical, 36)
            }
            group("已逾期", items.filter { $0.due < today }, active: active, stats: stats)
            group("今天", items.filter { $0.due == today }, active: active, stats: stats)
            group("接下来", items.filter { $0.due > today }, active: active, stats: stats)
        }
        .padding(8).ledgerPanel()
        .coordinateSpace(name: "todo.board")
        .onPreferenceChange(TodoLandmarks.self) { marks = $0 }
        .overlay {
            ForEach(flights) { flight in
                TodoFlightView(flight: flight) {
                    departing[flight.id] = nil
                } end: {
                    withAnimation(LedgerMotion.change.animation(reduceMotion: reduced)) {
                        flights.removeAll { $0.id == flight.id }
                    }
                }
            }
        }
        .ledgerMotion(.reveal, value: items.map(\.id))
        .ledgerMotion(.selection, value: active)
        .ledgerMotion(.reveal, value: expanded)
        .onChange(of: reduced) { _, value in
            if value {
                flights.removeAll()
                departing.removeAll()
            }
        }
        .onChange(of: store.todoState.rollback) { _, change in
            guard let change else { return }
            let request = change.command.request
            departing[request] = nil
            flights.removeAll { $0.id == request }
            if amounts[change.id] != nil && typing == nil {
                expanded = change.id
                selected = change.id
            }
            if receipt?.request == request { receipt = nil }
        }
        .task(id: receipt?.request) {
            guard let receipt, receipt.action == .undo, !reduced else { return }
            // 等待恢复行产生坐标，远离可见进度条时退化成原地恢复。
            do { try await Task.sleep(for: .milliseconds(95)) } catch { return }
            guard let item = items.first(where: { $0.id == receipt.occurrenceID }) else { return }
            fly(item, receipt, stats: stats, reverse: true)
        }
    }

    // 勾离开原位后才补位，避免下一行短暂出现在勾的下方。
    private func rows(_ pending: [TodoOccurrence], handled: Set<String>) -> [TodoOccurrence] {
        guard !departing.isEmpty else { return pending }
        return (pending + departing.values.filter { handled.contains($0.id) }).sorted(by: TodoOccurrence.ordered)
    }

    private func paidLabel(_ stats: TodoSummary) -> String {
        let prefix = "已关联 \(stats.paid.count) 笔支出"
        return hidden ? prefix : prefix + " · " + LedgerMoney.display(stats.actual)
    }

    @ViewBuilder private func group(_ title: String, _ items: [TodoOccurrence], active: String?, stats: TodoSummary) -> some View {
        if !items.isEmpty {
            HStack {
                Text(title).font(.subheadline.bold())
                Text("\(items.count)").font(.caption.bold().monospacedDigit())
                Spacer()
            }
            .foregroundStyle(title == "已逾期" ? LedgerStyle.coral : LedgerStyle.secondary)
            .padding(.horizontal, 12).padding(.top, 8)
            ForEach(items) { item in
                let leaving = departing.values.contains { $0.id == item.id }
                row(item, active: item.id == active, stats: stats)
                    .opacity(leaving ? 0 : 1)
                    .ledgerMotion(.change, value: leaving)
                    .allowsHitTesting(!leaving)
                    .accessibilityHidden(leaving)
                    .contextMenu {
                        if !leaving && store.retainedEntry(for: item.id) == nil {
                            Button("跳过本次", systemImage: "forward.end") {
                                complete(item, item.command(.skip), stats)
                            }.disabled(store.todoLocked(item.id))
                        }
                    }
                    .transition(.asymmetric(insertion: .ledgerReveal, removal: .opacity))
            }
        }
    }

    private func row(_ item: TodoOccurrence, active: Bool, stats: TodoSummary) -> some View {
        let preset = item.plan.spec.expense
        let linked = store.retainedEntry(for: item.id)
        let quick = item.due <= today
        let plain = preset == nil && linked == nil
        let locked = store.todoLocked(item.id) || (store.busy && store.todoState.queue.isEmpty)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Button {
                    if plain && quick { complete(item, item.command(.complete), stats) }
                    else { select(item) }
                } label: {
                    TodoCircle().todoLandmark(item.id)
                        .frame(width: 44, height: 48).contentShape(Rectangle())
                }
                .ledgerPress()
                .accessibilityLabel((plain && quick ? "完成" : "选择") + item.plan.spec.title)
                .accessibilityIdentifier(plain && quick ? "todo.quick" : "todo.select")
                .disabled(locked)
                Button { detail(item) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.plan.spec.title).font(.headline)
                        Text(subtitle(item)).font(.caption)
                            .foregroundStyle(item.due < today ? LedgerStyle.coral : LedgerStyle.secondary)
                        if let linked {
                            Text("已有账目 · " + (hidden ? "••••" : LedgerMoney.display(Decimal(linked.amount))))
                                .font(.caption).foregroundStyle(LedgerStyle.teal)
                        } else if let preset, active || preset.amount != nil {
                            Text(expenseLabel(preset)).font(.caption).foregroundStyle(LedgerStyle.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.ledgerPress().accessibilityIdentifier("todo.focus").disabled(store.busy)
                Button { detail(item) } label: {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(LedgerStyle.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.ledgerPress().accessibilityLabel("查看" + item.plan.spec.title).accessibilityIdentifier("todo.open")
                    .disabled(store.busy)
            }
            if !quick {
                HStack {
                    if let amount = preset?.amount, !hidden, linked == nil {
                        Text(LedgerMoney.display(Decimal(amount))).font(.subheadline.bold().monospacedDigit())
                    }
                    Spacer()
                    Button("提前办理") { detail(item) }.accessibilityIdentifier("todo.early").disabled(store.busy)
                }
                .font(.subheadline).buttonStyle(.borderless)
                .padding(.leading, 46).padding(.trailing, 14).frame(minHeight: 44)
            } else if !plain {
                payment(item, linked, stats)
                    .padding(.leading, size.isAccessibilitySize ? 8 : 46).padding(.trailing, 10)
                    .disabled(locked)
            }
        }
        .padding(.vertical, 8)
        .background {
            if active {
                RoundedRectangle(cornerRadius: 15).fill(LedgerStyle.well.opacity(0.72))
                    .matchedGeometryEffect(id: "focus", in: focus)
            }
        }
    }

    @ViewBuilder private func payment(_ item: TodoOccurrence, _ linked: Entry?, _ stats: TodoSummary) -> some View {
        if expanded == item.id, var expense = item.plan.spec.expense, linked == nil {
            let amount = Binding(get: { amounts[item.id] ?? "" }, set: { amounts[item.id] = $0 })
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("¥").foregroundStyle(LedgerStyle.secondary)
                    TextField("实付金额", text: amount).keyboardType(.decimalPad)
                        .font(.title2.bold().monospacedDigit()).focused($typing, equals: item.id)
                        .accessibilityIdentifier("todo.amount")
                    Button("收起") { expanded = nil }.buttonStyle(.borderless).font(.subheadline)
                }.padding(10).background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 12))
                if let issue = LedgerMoney.inputError(amount.wrappedValue) {
                    Text(issue).font(.caption).foregroundStyle(LedgerStyle.coral)
                }
                let cents = LedgerMoney.cents(amount.wrappedValue)
                Button {
                    expense.amount = cents
                    complete(item, item.command(.record, expense: expense), stats)
                } label: {
                    Text("完成并记账" + (hidden ? "" : (cents.map { " " + LedgerMoney.display(Decimal($0)) } ?? "")))
                        .frame(maxWidth: .infinity)
                }.ledgerPrimaryButton().disabled(cents == nil).accessibilityIdentifier("todo.complete")
                    .ledgerMotion(.feedback, value: cents != nil)
            }.padding(.top, 8).transition(.ledgerReveal)
        } else {
            Button {
                if let linked {
                    var command = item.command(.reuse)
                    command.entryId = linked.id
                    command.entryRevision = linked.revision
                    complete(item, command, stats)
                } else if let preset = item.plan.spec.expense, let workspace = store.workspace {
                    if preset.issue(in: workspace) != nil { detail(item) }
                    else if preset.amount == nil {
                        selected = item.id
                        expanded = item.id
                        typing = item.id
                    } else { complete(item, item.command(.record, expense: preset), stats) }
                }
            } label: {
                Text(linked == nil ? item.actionTitle(hidden: hidden) : "完成并保留原账目")
                    .font(.subheadline.bold()).padding(.horizontal, 14).frame(minHeight: 44)
                    .foregroundStyle(LedgerStyle.teal)
                    .background(LedgerStyle.teal.opacity(0.10), in: Capsule())
            }
            .ledgerPress().accessibilityIdentifier("todo.quick").padding(.top, 6)
        }
    }

    private func subtitle(_ item: TodoOccurrence) -> String {
        let spec = item.plan.spec
        var labels = [item.due == today ? "今天" : item.due, spec.frequency]
        if let reminder = spec.reminder { labels.append(reminder) }
        return labels.joined(separator: " · ")
    }

    private func expenseLabel(_ value: TodoExpense) -> String {
        let book = store.books.first { $0.id == value.bookId }?.name ?? "原账本不可用"
        let account = store.accounts.first { $0.id == value.accountId }?.displayName
        return [book, value.category, account].compactMap { $0 }.joined(separator: " · ")
    }

    private func select(_ item: TodoOccurrence) {
        if selected == item.id || item.plan.spec.expense == nil {
            detail(item)
        } else {
            selected = item.id
            expanded = nil
        }
    }

    private func complete(_ item: TodoOccurrence, _ command: TodoCommand, _ stats: TodoSummary) {
        guard store.stageTodo(command, for: item) else { return }
        selected = nil
        expanded = nil
        typing = nil
        receipt = command
        fly(item, command, stats: stats, reverse: false)
    }

    private func fly(_ item: TodoOccurrence, _ command: TodoCommand, stats: TodoSummary, reverse: Bool) {
        guard !reduced, let rect = marks[item.id] else { return }
        let start = CGPoint(x: rect.midX, y: rect.midY)
        var target: CGPoint?
        departing = departing.filter { $0.value.id != item.id }
        if !reverse { departing[command.request] = item }
        let skipped = command.action == .skip || (reverse && restoringSkip)
        if !skipped, item.due == today, let meter = marks["meter"], abs(meter.midY - start.y) < 430 {
            target = TodoMeter.destination(meter, index: stats.history.count, total: stats.total)
        }
        flights.removeAll { $0.item.id == item.id }
        flights.append(TodoFlight(id: command.request, item: item, start: start,
                                  target: target, reverse: reverse, skipped: skipped))
    }
}
