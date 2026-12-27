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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var category: String
    @State private var input: String
    @State private var confirming = false
    @FocusState private var focused: Bool
    let draft: BudgetDraft

    init(draft: BudgetDraft) {
        self.draft = draft
        _category = State(initialValue: draft.budget.category)
        _input = State(initialValue: draft.budget.revision > 0 ? LedgerMoney.input(draft.budget.amount) : "")
    }

    private var title: String { category.isEmpty ? "总预算" : "\(category)预算" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("\(draft.budget.period) · \(title)").font(.headline)
                    HStack {
                        Text("¥")
                        TextField("0.00", text: $input)
                            .keyboardType(.decimalPad)
                            .focused($focused)
                            .accessibilityLabel("预算金额（元）")
                            .accessibilityIdentifier("budget.amount")
                        if focused {
                            Button("收起键盘", systemImage: "keyboard.chevron.compact.down") { focused = false }
                                .labelStyle(.iconOnly)
                                .font(.body)
                                .frame(minWidth: 36, minHeight: 40)
                        }
                    }
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .minimumScaleFactor(0.55)
                    .padding(16)
                    .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 18))
                    if !input.isEmpty && LedgerMoney.cents(input) == nil {
                        Text("请输入大于零的金额，整数最多 10 位，小数最多 2 位")
                            .font(.footnote).foregroundStyle(.red)
                    }
                    if !draft.choices.isEmpty { choices }
                    if draft.budget.revision > 0 {
                        Button("删除预算", role: .destructive) { confirming = true }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityIdentifier("budget.delete")
                            .confirmationDialog("删除这项预算不会影响流水", isPresented: $confirming, titleVisibility: .visible) {
                                Button("确认删除", role: .destructive) { commit(deleting: true) }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LedgerStyle.paper)
            .navigationTitle(draft.budget.revision > 0 ? "编辑预算" : "设置预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(store.busy)
                        .accessibilityIdentifier("budget.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { commit(deleting: false) }
                        .disabled(store.busy || LedgerMoney.cents(input) == nil)
                        .accessibilityIdentifier("budget.save")
                }
            }
            .disabled(store.busy)
            .interactiveDismissDisabled(store.busy)
            .onAppear { focused = true }
        }
        .reportErrors(store)
    }

    private var choices: some View {
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4)
        return LazyVGrid(columns: columns, spacing: 16) {
            ForEach(draft.choices, id: \.self) { name in
                Button {
                    category = name
                } label: {
                    VStack(spacing: 5) {
                        CategoryIcon(category: name, selected: name == category)
                        Text(name).font(.subheadline).foregroundStyle(LedgerStyle.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(name == category ? .isSelected : [])
                .accessibilityIdentifier("budget.choice.\(name)")
            }
        }
    }

    private func commit(deleting: Bool) {
        var budget = draft.budget
        if !deleting {
            guard let amount = LedgerMoney.cents(input) else { return }
            budget.amount = amount
            budget.category = category
        }
        Task {
            await store.run {
                guard store.currentBook?.id == budget.bookId else { throw Failure("账本已切换，请重新选择预算") }
                if deleting {
                    try await store.deleteBudget(budget)
                } else {
                    try await store.saveBudget(budget)
                }
                dismiss()
            }
        }
    }
}
