import SwiftUI

// 计划模板与本次实付共用账本、分类、账户选择。失效的预设必须由用户明确替换。
struct TodoExpenseFields: View {
    @EnvironmentObject private var store: Store
    @Binding var expense: TodoExpense
    @Binding var amount: String
    var showAmount: Bool

    var body: some View {
        if showAmount {
            HStack {
                Text("¥").foregroundStyle(LedgerStyle.secondary)
                TextField("支出金额", text: $amount)
                    .font(.title2.bold().monospacedDigit()).keyboardType(.decimalPad)
                    .accessibilityIdentifier("todo.amount")
            }
            if let issue = LedgerMoney.inputError(amount) {
                Text(issue).font(.footnote).foregroundStyle(LedgerStyle.coral)
            }
        }
        let books = store.books.filter { !$0.archived }
        let accounts = store.accounts.filter { !$0.archived }
        let choices = (store.workspace?.choices("expense") ?? []).filter {
            store.workspace?.children(of: $0).isEmpty == true
        }
        Picker("账本", selection: $expense.bookId) {
            if !books.contains(where: { $0.id == expense.bookId }) {
                Text("请选择账本").tag(expense.bookId)
            }
            ForEach(books) { Text($0.name).tag($0.id) }
        }
        Picker("支出分类", selection: $expense.category) {
            if !choices.contains(expense.category) { Text("请选择分类").tag(expense.category) }
            ForEach(choices, id: \.self) { Text($0).tag($0) }
        }
        Picker("支付账户", selection: $expense.accountId) {
            Text("不关联账户").tag(String?.none)
            if let id = expense.accountId, !accounts.contains(where: { $0.id == id }) {
                Text("请选择账户").tag(Optional(id))
            }
            ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
        }
        if let workspace = store.workspace, let issue = expense.issue(in: workspace) {
            Text(issue).font(.footnote).foregroundStyle(LedgerStyle.coral)
        }
    }
}

private struct TodoDraft: Equatable {
    var title: String
    var note: String
    var first: Date
    var unit: TodoUnit
    var step: Int
    var ends: Bool
    var end: Date
    var reminds: Bool
    var time: Date
    var advance: Int
    var records: Bool
    var expense: TodoExpense
    var fixed: Bool
    var amount: String

    init(_ spec: TodoSpec, book: String) {
        title = spec.title
        note = spec.note
        first = LedgerDate.date(spec.start) ?? Date()
        unit = spec.unit
        step = spec.step
        ends = spec.end != nil
        end = spec.end.flatMap(LedgerDate.date) ?? first
        reminds = spec.minute != nil
        let minute = spec.minute ?? 540
        time = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        advance = spec.advance ?? 0
        records = spec.expense != nil
        expense = spec.expense ?? TodoExpense(bookId: book, category: "其他")
        fixed = !records || expense.amount != nil
        amount = expense.amount.map(LedgerMoney.input) ?? ""
    }

    var spec: TodoSpec {
        var value = TodoSpec(title: title.trimmed, note: note.trimmed, start: LedgerDate.key(first),
                             unit: unit, step: unit == .once ? 1 : step)
        if unit != .once && ends { value.end = LedgerDate.key(end) }
        if reminds {
            let clock = Calendar.current
            value.minute = clock.component(.hour, from: time) * 60 + clock.component(.minute, from: time)
            value.advance = advance
        }
        if records {
            value.expense = expense
            value.expense?.amount = fixed ? LedgerMoney.cents(amount) : nil
        }
        return value
    }
}

struct TodoEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    private let plan: TodoPlan
    private let initial: TodoDraft
    @State private var draft: TodoDraft
    @State private var discard = false
    @State private var confirmChange = false

    init(plan: TodoPlan, book: String) {
        self.plan = plan
        let value = TodoDraft(plan.spec, book: book)
        initial = value
        _draft = State(initialValue: value)
    }

    private var canSave: Bool {
        guard draft.spec.valid, !store.busy else { return false }
        if !draft.records { return true }
        guard store.canPay, let workspace = store.workspace else { return false }
        return draft.expense.issue(in: workspace) == nil && (!draft.fixed || draft.spec.expense?.amount != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("事项名称，如缴纳停车费", text: $draft.title)
                        .accessibilityIdentifier("todo.title")
                    if draft.title.trimmed.unicodeScalars.count > 64 { Text("名称最多 64 字").foregroundStyle(LedgerStyle.coral) }
                    TextField("备注（选填）", text: $draft.note, axis: .vertical)
                    if draft.note.trimmed.unicodeScalars.count > 500 { Text("备注最多 500 字").foregroundStyle(LedgerStyle.coral) }
                }
                schedule
                if store.canPay {
                    Section {
                        Toggle("完成时记账", isOn: $draft.records).accessibilityIdentifier("todo.record")
                        if draft.records {
                            Picker("金额方式", selection: $draft.fixed) {
                                Text("固定金额").tag(true)
                                Text("完成时填写").tag(false)
                            }.pickerStyle(.segmented)
                            TodoExpenseFields(expense: $draft.expense, amount: $draft.amount, showAmount: draft.fixed)
                        }
                    } footer: {
                        Text(draft.records ? "只有点「完成并记账」才会产生支出，不会实际扣款。" : "完成后仅更新待办状态。")
                    }
                }
                reminders
            }
            .ledgerMotion(.reveal, value: draft.records)
            .ledgerMotion(.reveal, value: draft.reminds)
            .ledgerMotion(.change, value: draft.fixed)
            .ledgerMotion(.change, value: draft.spec.frequency)
            .ledgerMotion(.reveal, value: draft.ends)
            .scrollDismissesKeyboard(.interactively)
            .disabled(store.saving)
            .navigationTitle(plan.revision == 0 ? "新建待办" : "编辑计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if draft == initial { dismiss() } else { discard = true }
                    }.disabled(store.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if plan.revision > 0 && (draft.first != initial.first || draft.unit != initial.unit ||
                            draft.step != initial.step || draft.spec.end != initial.spec.end) {
                            confirmChange = true
                        } else { save() }
                    }.disabled(!canSave).accessibilityIdentifier("todo.save")
                }
            }
            .confirmationDialog("放弃本次修改？", isPresented: $discard) {
                Button("放弃修改", role: .destructive) { dismiss() }
            }
            .confirmationDialog("更改重复计划", isPresented: $confirmChange) {
                Button("重新安排未处理事项") { save() }
            } message: {
                Text("所有未处理事项（含逾期）将按新日期重新计算，原日期可能不再出现。已完成、跳过和已记账记录保持不变。")
            }
            .interactiveDismissDisabled(draft != initial || store.saving)
            .reportErrors(store)
        }.ledgerSheet()
    }

    private var schedule: some View {
        Section {
            DatePicker("首次到期", selection: $draft.first, in: TodoEditor.range, displayedComponents: .date)
                .onChange(of: draft.first) { _, value in draft.end = max(draft.end, value) }
            Menu {
                Button("不重复") { repeatEvery(.once) }
                Button("每天") { repeatEvery(.day) }
                Button("每周") { repeatEvery(.week) }
                Button("每月") { repeatEvery(.month) }
                Button("每季度") { repeatEvery(.month, 3) }
                Button("每半年") { repeatEvery(.month, 6) }
                Button("每年") { repeatEvery(.year) }
            } label: {
                HStack {
                    Text("重复")
                    Spacer()
                    Text(draft.spec.frequency).foregroundStyle(LedgerStyle.secondary)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("todo.repeat")
            if draft.unit != .once {
                Stepper("每 \(draft.step) \(draft.unit.name)", value: $draft.step, in: 1...365)
                Toggle("设置结束日期", isOn: $draft.ends)
                if draft.ends {
                    DatePicker("重复至", selection: $draft.end, in: draft.first...Self.range.upperBound, displayedComponents: .date)
                }
            }
        } footer: {
            if draft.unit != .once {
                let preview = TodoPlan(id: plan.id, spec: draft.spec, gaps: plan.gaps)
                let dates = preview.pending(today: LedgerDate.key(Date()), handled: store.todos.handled,
                                            future: 3, includePast: false).prefix(3).map(\.due)
                Text(dates.isEmpty ? "没有后续到期日" : "近期到期日  " + dates.joined(separator: "、"))
                    .ledgerReplacement(dates)
            }
        }
    }

    static var range: ClosedRange<Date> {
        let calendar = Calendar(identifier: .gregorian)
        return (calendar.date(from: DateComponents(year: 1900, month: 1, day: 1)) ?? .distantPast) ...
            (calendar.date(from: DateComponents(year: 9999, month: 12, day: 31)) ?? .distantFuture)
    }

    private var reminders: some View {
        Section {
            Toggle("提醒我", isOn: $draft.reminds).accessibilityIdentifier("todo.remind")
            if draft.reminds {
                DatePicker("提醒时间", selection: $draft.time, displayedComponents: .hourAndMinute)
                Stepper(draft.advance == 0 ? "到期当天" : "提前 \(draft.advance) 天", value: $draft.advance, in: 0...365)
            }
        } footer: {
            if draft.reminds {
                Text(store.isLocal ? "按设备本地时间提醒，锁屏不显示事项名称。已过去的提醒不会补发。" : "按设备本地时间提醒。已过去的提醒时间不会补发，锁屏会显示事项名称。")
            }
        }
    }

    private func repeatEvery(_ unit: TodoUnit, _ step: Int = 1) {
        draft.unit = unit
        draft.step = step
    }

    private func save() {
        let command = TodoCommand(action: plan.revision == 0 ? .create : .edit, id: plan.id, spec: draft.spec)
        Task {
            await store.runSaving {
                try await store.submitTodo(command, revision: plan.revision)
                if command.spec?.minute != nil {
                    await TodoReminders.shared.authorize(for: store)
                }
                dismiss()
            }
        }
    }
}
