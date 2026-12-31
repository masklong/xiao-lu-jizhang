import SwiftUI

struct BudgetDraft: Identifiable {
    let budget: LedgerBudget
    let choices: [String]
    var id: String { budget.id }

    init(summary: BudgetSummary, editing: LedgerBudget? = nil, category: String = "") {
        budget = editing ?? LedgerBudget(bookId: summary.bookID, period: summary.period.key, category: category, amount: 0)
        choices = editing == nil && !category.isEmpty ? summary.availableCategories : []
    }
}

struct BudgetEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var original: LedgerBudget
    @State private var category: String
    @State private var input: String
    @State private var confirming = false
    @FocusState private var focus: EditorField?
    let draft: BudgetDraft

    init(draft: BudgetDraft) {
        self.draft = draft
        _original = State(initialValue: draft.budget)
        _category = State(initialValue: draft.budget.category)
        _input = State(initialValue: draft.budget.revision > 0 ? LedgerMoney.input(draft.budget.amount) : "")
    }

    private var title: String { category.isEmpty ? "总预算" : "\(category)预算" }

    private var editing: Bool { original.revision > 0 }

    private var current: LedgerBudget? {
        var target = original
        target.category = category
        return target.current(in: store.budgets)
    }

    private var newer: LedgerBudget? {
        guard let current, current != original else { return nil }
        return current
    }

    private var changed: Bool {
        if category != original.category { return true }
        if !editing { return !input.trimmed.isEmpty }
        return LedgerMoney.cents(input) != original.amount
    }

    var body: some View {
        NavigationStack {
            if store.currentBook?.id != original.bookId {
                VStack(spacing: 16) {
                    Text("原账本已不可用，草稿不会转到其他账本。")
                    if !input.isEmpty { Text("\(title) · \(input) 元").textSelection(.enabled) }
                    Button("返回预算") { dismiss() }.ledgerPrimaryButton()
                }
                .padding(18)
            } else if editing && current == nil {
                RemovedDetail(identifier: "budget.return")
            } else {
                form
            }
        }
        .reportErrors(store)
    }

    private var form: some View {
        ScrollView {
            let warning = LedgerMoney.inputError(input)
            let conflict = newer
            let dirty = changed
            VStack(alignment: .leading, spacing: 14) {
                amountField
                if let warning {
                    Text(warning)
                        .font(.footnote).foregroundStyle(LedgerStyle.coral)
                        .ledgerReplacement(warning)
                        .transition(.opacity)
                }
                if let conflict {
                    review(conflict).transition(.ledgerReveal)
                }
                if !editing && !draft.choices.isEmpty {
                    BudgetCategoryPicker(choices: draft.choices, selection: $category)
                        .padding(16)
                        .ledgerPanel()
                }
                if editing && conflict == nil && dirty {
                    Button("还原本次修改", systemImage: "arrow.uturn.backward") {
                        input = LedgerMoney.input(original.amount)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("budget.reset")
                } else if editing && conflict == nil {
                    Button(role: .destructive) {
                        confirming = true
                    } label: {
                        Label("删除预算", systemImage: "trash")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("budget.delete")
                    .confirmationDialog("删除 \(original.period) 的\(title) \(LedgerMoney.display(Decimal(original.amount)))？流水不受影响。",
                                        isPresented: $confirming, titleVisibility: .visible) {
                        Button("确认删除", role: .destructive) { commit(deleting: true) }
                        Button("取消", role: .cancel) {}
                    }
                }
            }
            // 仅当校验提示、冲突或底部操作出现和消失时过渡，输入本身保持跟手。
            .ledgerMotion(.feedback, value: warning != nil)
            .ledgerMotion(.reveal, value: conflict != nil)
            .ledgerMotion(.feedback, value: editing && dirty)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .safeAreaInset(edge: .top, spacing: 0) { SyncFailureNotice() }
        .refreshable { await store.refresh() }
        .scrollDismissesKeyboard(.interactively)
        .ledgerScene()
        .navigationTitle(editing ? "编辑预算" : "设置预算")
        .navigationBarTitleDisplayMode(.inline)
        .editorActions("budget", busy: store.busy, dismiss: dismiss,
                       canSave: changed && newer == nil && LedgerMoney.cents(input) != nil, changed: changed) {
            commit(deleting: false)
        }
        .onAppear { focus = .amount }
    }

    private var amountField: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(draft.budget.period) · \(title)").font(.subheadline.weight(.medium))
                .foregroundStyle(LedgerStyle.secondary)
                .ledgerReplacement(title)
            EditorAmountField(editor: .budget, text: $input, focus: $focus)
        }
        .padding(18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero(.peach)
    }

    // 新旧金额在同一页核对。保留输入只更新比较基准，仍需再点保存才改变家人的预算。
    private func review(_ latest: LedgerBudget) -> some View {
        let matches = LedgerMoney.cents(input) == latest.amount
        return VStack(alignment: .leading, spacing: 8) {
            if latest.period != original.period || latest.category != category {
                Text("这项预算已移到其他周期或分类，请返回查看。")
            } else {
                Text("账本中的\(title)已是 \(LedgerMoney.display(Decimal(latest.amount)))。")
                    .ledgerNumber(Decimal(latest.amount))
                    .accessibilityIdentifier("budget.latest")
                if matches {
                    Button("完成") { dismiss() }
                        .frame(minHeight: 44)
                } else {
                    Button("使用新版") {
                        original = latest
                        input = LedgerMoney.input(latest.amount)
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("budget.useLatest")
                    Button("保留输入，继续编辑") { original = latest }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("budget.keepInput")
                }
            }
        }
        .font(.subheadline)
        .ledgerMotion(.feedback, value: matches)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .ledgerPanel()
    }

    private func commit(deleting: Bool) {
        guard newer == nil, !editing || current != nil else { return }
        var budget = original
        if !deleting {
            guard changed, let amount = LedgerMoney.cents(input) else { return }
            budget.amount = amount
            budget.category = category
        }
        Task {
            await store.runSaving {
                switch try await store.saveBudget(budget, deleting: deleting) {
                case .saved: dismiss()
                case .review: focus = nil
                }
            }
        }
    }
}

// 一级限额已设时仍可单独选其二级，一级只作为组名展示。
private struct BudgetCategoryPicker: View {
    let choices: [String]
    @Binding var selection: String

    var body: some View {
        let groups = Dictionary(grouping: choices.filter { ExpensePath($0).child != nil }) { ExpensePath($0).root }
        VStack(alignment: .leading, spacing: 14) {
            let roots = choices.filter { ExpensePath($0).child == nil }
            if !roots.isEmpty {
                if !groups.isEmpty { Text("一级分类 · 含全部下级支出").font(.subheadline.bold()) }
                EditorCategoryGrid(editor: .budget, choices: roots, selection: $selection)
            }
            ForEach(groups.keys.sorted(), id: \.self) { parent in
                Divider()
                Text(parent + " · 二级分类").font(.subheadline.bold())
                EditorCategoryGrid(editor: .budget, choices: groups[parent] ?? [], selection: $selection)
            }
        }
    }
}
