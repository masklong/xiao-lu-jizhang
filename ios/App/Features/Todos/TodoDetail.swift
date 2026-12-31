import SwiftUI

extension TodoOccurrence {
    func actionTitle(hidden: Bool) -> String {
        guard let expense = plan.spec.expense else { return "完成" }
        guard let amount = expense.amount else { return "填写金额" }
        if hidden { return "完成并记账" }
        return "完成并记账 " + LedgerMoney.display(Decimal(amount))
    }

    func command(_ action: TodoCommand.Action, expense: TodoExpense? = nil, date: Date = Date(),
                 note: String? = nil) -> TodoCommand {
        TodoCommand(action: action, id: plan.id, due: due, expense: expense,
                    date: action == .record ? LedgerDate.key(date) : nil, note: note)
    }
}

// 实付和计划分开编辑。快速完成只使用本期已展示且仍有效的默认值。
struct TodoDetail: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    let item: TodoOccurrence
    let finished: (TodoCommand) -> Void
    @State private var adjusting: Bool
    @State private var amount: String
    @State private var expense: TodoExpense
    @State private var paid = Date()
    @State private var note: String
    @State private var editing = false
    @State private var deleting = false
    @State private var discard = false
    @State private var submitting: TodoCommand?
    private let initialDate = LedgerDate.key(Date())

    init(item: TodoOccurrence, finished: @escaping (TodoCommand) -> Void) {
        self.item = item
        self.finished = finished
        let spec = item.plan.spec
        _expense = State(initialValue: spec.expense ?? TodoExpense(bookId: "", category: ""))
        _amount = State(initialValue: spec.expense?.amount.map(LedgerMoney.input) ?? "")
        _adjusting = State(initialValue: spec.expense != nil && spec.expense?.amount == nil)
        _note = State(initialValue: spec.title)
    }

    private var changed: Bool {
        guard adjusting, let initial = item.plan.spec.expense else { return false }
        return amount != (initial.amount.map(LedgerMoney.input) ?? "") || expense != initial
            || note != item.plan.spec.title || LedgerDate.key(paid) != initialDate
    }

    private var stale: Bool {
        !store.todos.plans.contains(item.plan) || store.todos.handled.contains(item.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(item.plan.spec.title).font(.title2.bold())
                    LabeledContent("到期日", value: item.due)
                    LabeledContent("重复", value: item.plan.spec.frequency)
                    if let reminder = item.plan.spec.reminder { LabeledContent("提醒", value: reminder) }
                    if !item.plan.spec.note.isEmpty { Text(item.plan.spec.note).foregroundStyle(LedgerStyle.secondary) }
                }
                if let command = submitting {
                    Label(command.action == .skip ? "已跳过本次" : "已完成",
                          systemImage: command.action == .skip ? "forward.end.circle" : "checkmark.circle.fill")
                        .foregroundStyle(command.action == .skip ? LedgerStyle.secondary : LedgerStyle.mint)
                        .font(.title3.bold()).transition(.ledgerCheck)
                } else if store.todoLocked(item.id) {
                    Button("核对本次结果") { Task { await store.refresh() } }
                } else if stale {
                    Text("这期待办已有变化，请返回列表核对。")
                } else {
                    if let linked = store.retainedEntry(for: item.id) {
                        Section("已关联原账目") {
                            Text(linked.date + " · " + linked.categoryTitle)
                            if !hidden { Text(LedgerMoney.display(Decimal(linked.amount))) }
                            Button("完成并保留原账目") {
                                var command = item.command(.reuse)
                                command.entryId = linked.id
                                command.entryRevision = linked.revision
                                submit(command)
                            }
                        }
                    } else if let preset = item.plan.spec.expense, let workspace = store.workspace {
                        expenseSection(preset, workspace)
                    } else {
                        Section {
                            Button("完成") { submit(item.command(.complete)) }.accessibilityIdentifier("todo.complete")
                        }
                    }
                    if store.retainedEntry(for: item.id) == nil {
                        Section {
                            if item.plan.spec.expense != nil {
                                Button("仅完成，不记账") { submit(item.command(.complete)) }
                            }
                            Button("跳过本次") { submit(item.command(.skip)) }.accessibilityIdentifier("todo.skip")
                        }
                    }
                    Section("计划") {
                        if item.plan.state == .active {
                            Button(item.plan.spec.unit == .once ? "编辑待办" : "编辑所有未处理期次") { editing = true }
                        }
                        Button("删除计划", role: .destructive) { deleting = true }
                    }
                }
            }
            .ledgerMotion(.change, value: submitting?.request)
            .onChange(of: submitting != nil && store.todoState.queue.isEmpty) { _, ready in
                guard ready, let command = submitting else { return }
                if let workspace = store.workspace, command.confirmed(in: workspace, revision: item.plan.revision) {
                    finished(command)
                    dismiss()
                } else {
                    submitting = nil
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(store.busy)
            .navigationTitle("待办详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if changed { discard = true } else { dismiss() }
                    }.disabled(store.saving)
                }
            }
            .interactiveDismissDisabled(changed || store.saving)
            .confirmationDialog("放弃本次实付修改？", isPresented: $discard) {
                Button("放弃修改", role: .destructive) { dismiss() }
            }
            .confirmationDialog("删除计划及所有未处理事项？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除计划", role: .destructive) {
                    submit(TodoCommand(action: .delete, id: item.plan.id))
                }
            } message: { Text("历史记录和已生成的流水会保留。") }
            .sheet(isPresented: $editing, onDismiss: { if stale { dismiss() } }) {
                TodoEditor(plan: item.plan, book: store.currentBook?.id ?? "")
            }
            .reportErrors(store)
        }.ledgerSheet()
    }

    private func expenseSection(_ preset: TodoExpense, _ workspace: LedgerWorkspace) -> some View {
        Section("本次支出") {
            if adjusting {
                TodoExpenseFields(expense: $expense, amount: $amount, showAmount: true)
                DatePicker("记账日期", selection: $paid, in: TodoEditor.range, displayedComponents: .date)
                TextField("流水备注", text: $note, axis: .vertical)
                if note.trimmed.unicodeScalars.count > 500 {
                    Text("备注最多 500 字").foregroundStyle(LedgerStyle.coral)
                }
            } else {
                LabeledContent("账本", value: workspace.books.first { $0.id == preset.bookId }?.name ?? "已删除")
                LabeledContent("分类", value: preset.category)
                if let id = preset.accountId {
                    LabeledContent("账户", value: workspace.accounts.first { $0.id == id }?.displayName ?? "已删除")
                }
                if let issue = preset.issue(in: workspace) { Text(issue).foregroundStyle(LedgerStyle.coral) }
                Button("修改本次金额或记账信息") { adjusting = true }
            }
            Button {
                var value = expense
                value.amount = LedgerMoney.cents(amount)
                submit(item.command(.record, expense: value, date: adjusting ? paid : Date(), note: note.trimmed))
            } label: {
                Text(adjusting ? "完成并记账" : item.actionTitle(hidden: hidden)).frame(maxWidth: .infinity)
            }
            .ledgerPrimaryButton()
            .disabled(LedgerMoney.cents(amount) == nil || expense.issue(in: workspace) != nil || note.trimmed.unicodeScalars.count > 500)
            .accessibilityIdentifier("todo.complete")
        }
    }

    private func submit(_ command: TodoCommand) {
        if command.action != .delete {
            if store.stageTodo(command, for: item) { submitting = command }
            return
        }
        Task {
            await store.runSaving {
                try await store.submitTodo(command, revision: item.plan.revision)
                finished(command)
                dismiss()
            }
        }
    }
}
