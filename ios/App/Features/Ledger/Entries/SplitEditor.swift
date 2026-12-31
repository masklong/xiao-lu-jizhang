import SwiftUI

// 子表单独立存放输入中的小数点和空值，完成后才向主草稿交付完整份额。
struct SplitDraft: Equatable {
    let total: Int
    let budget: Bool
    private(set) var paths: [String]
    var inputs: [String: String]

    init(total: Int, parts: [EntrySplit]?, budget: Bool = false) {
        self.budget = budget
        self.total = total
        paths = (parts ?? []).map(\.category)
        inputs = Dictionary(uniqueKeysWithValues: (parts ?? []).map { ($0.category, LedgerMoney.input($0.amount)) })
    }

    func amount(_ path: String) -> Int {
        LedgerMoney.cents(inputs[path] ?? "") ?? 0
    }

    var distribution: BudgetDistribution {
        BudgetDistribution(Dictionary(uniqueKeysWithValues: paths.map { ($0, amount($0)) }), nested: budget)
    }

    var balance: Decimal { Decimal(total) - distribution.assigned }

    var overdrawn: String? {
        distribution.childBalances.filter { $0.value < 0 }.keys.min()
    }

    var canDivide: Bool {
        paths.count >= 2 && total >= paths.count && distribution.childBalances.isEmpty
    }

    var result: [EntrySplit]? {
        let parts = paths.map { EntrySplit(category: $0, amount: amount($0)) }
        if budget {
            guard balance >= 0, overdrawn == nil, parts.allSatisfy({ $0.amount > 0 }) else { return nil }
            return parts
        }
        return EntrySplit.valid(parts, total: total) ? parts : nil
    }

    mutating func add(_ path: String) {
        guard budget || paths.count < EntrySplit.limit, !paths.contains(path) else { return }
        paths.append(path)
    }

    mutating func remove(_ path: String) {
        paths.removeAll { $0 == path }
        inputs[path] = nil
    }

    mutating func fill(_ path: String) {
        let value = distribution.available(path, total: total) + Decimal(amount(path))
        guard paths.contains(path), value > 0 else { return }
        // 剩余额度以整分计算，正值不超过对应的总额或一级限额。
        inputs[path] = LedgerMoney.input(NSDecimalNumber(decimal: value).intValue)
    }

    mutating func divide() {
        guard canDivide else { return }
        // 余数按选择顺序逐分分配。
        for (index, path) in paths.enumerated() {
            inputs[path] = LedgerMoney.input(total / paths.count + (index < total % paths.count ? 1 : 0))
        }
    }
}

struct SplitEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var draft: SplitDraft
    @State private var targeted = false
    @FocusState private var focus: String?
    let choices: [String]
    let initial: SplitDraft
    @State private var confirmingRemoval = false
    private enum Destination {
        case entry(([EntrySplit]?) -> Void)
        case allocation(BudgetAllocation, () -> Void)
    }
    private let destination: Destination

    init(allocation: BudgetAllocation, saved: @escaping () -> Void) {
        let initial = SplitDraft(total: allocation.total.amount, parts: allocation.original, budget: true)
        self.initial = initial
        choices = allocation.choices
        destination = .allocation(allocation, saved)
        _draft = State(initialValue: initial)
    }

    init(total: Int, parts: [EntrySplit]?, choices: [String], apply: @escaping ([EntrySplit]?) -> Void) {
        let initial = SplitDraft(total: total, parts: parts)
        self.initial = initial
        self.choices = choices
        destination = .entry(apply)
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        pool
                        palette
                        if !draft.paths.isEmpty {
                            let distribution = draft.distribution
                            VStack(spacing: 6) {
                                if !distribution.childBalances.isEmpty {
                                    Text("二级限额从已设的一级限额中分配，不重复占用总额。")
                                        .font(.footnote).foregroundStyle(LedgerStyle.secondary)
                                }
                                ForEach(draft.paths, id: \.self) { path in
                                    row(path, available: distribution.available(path, total: draft.total)).id(path)
                                    if path != draft.paths.last { Divider() }
                                }
                            }
                            .padding(14).ledgerPanel()
                        }
                        if case .entry(let apply) = destination, !initial.paths.isEmpty {
                            Button("改回单一分类") { apply(nil); dismiss() }
                                .frame(minHeight: 44).accessibilityIdentifier("split.clear")
                        }
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focus) { _, path in
                    if let path { proxy.scrollTo(path, anchor: .center) }
                }
            }
            .ledgerScene()
            .navigationTitle(draft.budget ? "分配预算" : "拆分支出")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(draft != initial || store.saving)
            .disabled(store.saving)
            .confirmationDialog("移除以下分类限额？不会删除流水。", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("移除并保存", role: .destructive) { finish() }
            } message: {
                Text(removed.joined(separator: "、"))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(store.saving).accessibilityIdentifier("split.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.budget ? "保存" : "完成") {
                        if draft.budget && !removed.isEmpty { confirmingRemoval = true }
                        else { finish() }
                    }
                    .disabled(!canFinish)
                    .ledgerMotion(.feedback, value: canFinish)
                    .accessibilityIdentifier("split.done")
                }
            }
        }
    }

    private var removed: [String] { initial.paths.filter { !draft.paths.contains($0) } }

    private var canFinish: Bool {
        guard let parts = draft.result, !store.busy else { return false }
        if case .allocation(let source, _) = destination { return !source.changes(to: parts).isEmpty }
        return true
    }

    private func finish() {
        guard let parts = draft.result else { return }
        switch destination {
        case .entry(let apply):
            apply(parts)
            dismiss()
        case .allocation(let source, let saved):
            Task {
                await store.runSaving {
                    try await store.allocate(source, parts: parts)
                    saved()
                    dismiss()
                }
            }
        }
    }

    private var items: [LiquidItem] {
        var items: [LiquidItem] = []
        if draft.balance != 0 {
            items.append(LiquidItem(id: "", name: draft.balance > 0 ? "待分配" : "已超出",
                                    amount: abs(draft.balance), symbol: "yensign"))
        }
        for path in draft.paths.suffix(LiquidItem.visibleLimit - items.count) {
            items.append(LiquidItem(id: path, name: ExpensePath(path).child ?? path, amount: Decimal(draft.amount(path))))
        }
        return items
    }

    private var pool: some View {
        VStack(spacing: 6) {
            let row = typeSize.ledgerRow(spacing: 8)
            row {
                Text(hidden ? "总额 ••••" : "总额 " + LedgerMoney.display(Decimal(draft.total))).font(.headline)
                Spacer(minLength: 0)
                Button("均分") { focus = nil; draft.divide() }
                    .disabled(!draft.canDivide)
                    .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("split.divide")
            }
            if !hidden && !typeSize.isAccessibilitySize {
                LiquidCluster(items: items, targeted: targeted) { path in
                    if !path.isEmpty { focus = path }
                    else if let empty = draft.paths.first(where: { draft.amount($0) == 0 }) { focus = empty }
                }
            }
            Text(status)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(draft.balance < 0 || draft.overdrawn != nil ? LedgerStyle.coral : LedgerStyle.secondary)
                .accessibilityIdentifier("split.status")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .ledgerHero(targeted ? .mint : .blue)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { values, _ in
            guard values.count == 1, let path = values.first, canAdd(path) else { return false }
            focus = nil
            draft.add(path)
            return true
        } isTargeted: { targeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("split.pool")
    }

    private var status: String {
        if draft.budget {
            if let root = draft.overdrawn { return "子项已超出「" + root + "」限额" }
            if draft.paths.isEmpty { return "点选或拖入分类，可保留未分配额度" }
            if draft.paths.contains(where: { draft.amount($0) == 0 }) { return "请填写各类限额，子项优先占用父级额度" }
            if draft.balance == 0 { return "已全部分配" }
            if draft.balance > 0 { return hidden ? "尚有未分配额度" : "待分配 " + LedgerMoney.display(draft.balance) }
        }
        if draft.paths.count < 2 && !draft.budget { return "点选或拖入至少两个分类" }
        if !draft.budget && draft.total < draft.paths.count { return "每类至少 0.01 元，请减少分类" }
        if draft.result != nil { return "已分配到 \(draft.paths.count) 类 · 只记一笔" }
        if draft.balance == 0 { return "每个分类都需填写有效金额" }
        let title = draft.balance < 0 ? "超出 " : "还需分配 "
        return title + (hidden ? "••••" : LedgerMoney.display(abs(draft.balance)))
    }

    private func canAdd(_ path: String) -> Bool {
        choices.contains(path) && !draft.paths.contains(path) && (draft.budget || draft.paths.count < EntrySplit.limit)
    }

    private var palette: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(choices, id: \.self) { path in
                    let selected = draft.paths.contains(path)
                    Button {
                        focus = nil
                        draft.add(path)
                    } label: {
                        VStack(spacing: 5) {
                            CategoryIcon(category: path, selected: selected)
                            Text(path).font(.caption).lineLimit(2)
                        }
                        .frame(minWidth: 56, maxWidth: 112)
                    }
                    .ledgerPress()
                    .disabled(!canAdd(path))
                    .accessibilityIdentifier("split.add." + path)
                    // 系统单独承载拖拽预览，主动传入当前空间的图标环境。
                    .draggable(path) { CategoryIcon(category: path).environmentObject(store) }
                }
            }.padding(.vertical, 6)
        }
    }

    private func row(_ path: String, available: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let layout = typeSize.ledgerRow(spacing: 8)
            layout {
                Text(path).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    AnimatedAmountInput(text: Binding(
                        get: { draft.inputs[path] ?? "" },
                        set: { value in
                            if draft.paths.contains(path) { draft.inputs[path] = value }
                        }
                    ), style: .split)
                        .focused($focus, equals: path)
                        .frame(minWidth: 90, minHeight: 44)
                        .accessibilityLabel(path + "金额（元）")
                        .accessibilityIdentifier("split.amount." + path)
                    Button("填余款") { focus = nil; draft.fill(path) }
                        .font(.footnote.weight(.medium)).frame(minHeight: 44)
                        .disabled(available + Decimal(draft.amount(path)) <= 0 || available == 0)
                        .accessibilityIdentifier("split.fill." + path)
                    if focus == path {
                        Button { focus = nil } label: {
                            Image(systemName: "keyboard.chevron.compact.down").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("收起键盘").accessibilityIdentifier("split.keyboard")
                    } else {
                        Button {
                            focus = nil
                            draft.remove(path)
                        } label: {
                            Image(systemName: "minus.circle").frame(width: 44, height: 44)
                        }
                        .foregroundStyle(LedgerStyle.coral).accessibilityLabel("移除" + path)
                        .accessibilityIdentifier("split.remove." + path)
                    }
                }
            }
            if let error = LedgerMoney.inputError(draft.inputs[path] ?? "") {
                Text(error).font(.caption).foregroundStyle(LedgerStyle.coral)
            }
        }
    }
}
