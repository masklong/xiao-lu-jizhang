import SwiftUI

struct BudgetView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    @State private var unit = ReportPeriod.Unit.month
    @State private var allocation: BudgetAllocation?
    @State private var draft: BudgetDraft?
    @State private var detail: ReportDetail?
    @State private var copyReceipt: LedgerReceipt?
    @AccessibilityFocusState private var totalFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                let period = ReportPeriod(unit, containing: month)
                PeriodControls(date: $month, unit: $unit, period: period, budget: true)
                if let period, let book = store.currentBook {
                    content(BudgetSummary(entries: store.entries, budgets: store.budgets, bookID: book.id, period: period,
                                          choices: store.workspace?.choices("expense") ?? LedgerCategory.expenses))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
        .refreshable { await store.refresh() }
        .sheet(item: $allocation) { source in
            SplitEditor(allocation: source) { copyReceipt = LedgerReceipt(message: "已保存预算分配") }
                .reportErrors(store).ledgerSheet()
        }
        .sheet(item: $draft, onDismiss: { totalFocused = true }) { BudgetEditor(draft: $0).ledgerSheet() }
        .sheet(item: $detail, onDismiss: { totalFocused = true }) { ReportEntries(detail: $0).ledgerSheet() }
        .overlay(alignment: .bottom) {
            LedgerConfirmation(receipt: $copyReceipt, identifier: "budget.copied", duration: .seconds(3))
        }
        .sensoryFeedback(.success, trigger: copyReceipt?.id) { _, new in new != nil }
        .onChange(of: month) { _, _ in copyReceipt = nil }
        .onChange(of: unit) { _, _ in copyReceipt = nil }
        .onChange(of: store.currentBook?.id) { _, _ in
            copyReceipt = nil
        }
    }

    @ViewBuilder private func content(_ summary: BudgetSummary) -> some View {
        let row = typeSize.ledgerRow(spacing: 8)
        VStack(alignment: .leading, spacing: 14) {
            if let usage = summary.total {
                HStack {
                    Text(usage.exceeded ? "预算已超出" : "预算剩余").font(.headline)
                        .ledgerReplacement(usage.exceeded)
                    Spacer()
                    if store.allows(.budget) { editButton(summary).accessibilityFocused($totalFocused) }
                }
                HStack {
                    Text(LedgerMoney.display(abs(usage.balance)))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(usage.exceeded ? LedgerStyle.coral : LedgerStyle.ink)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .ledgerNumber(abs(usage.balance))
                        .accessibilityIdentifier("budget.remaining")
                    Spacer(minLength: 2)
                    if !typeSize.isAccessibilitySize { BudgetReserve(usage: usage) }
                }
                BudgetProgress(usage: usage)
                if store.allows(.budget) {
                    Button {
                        allocation = BudgetAllocation(total: usage.budget, categories: summary.limits.categories,
                                                      choices: store.workspace?.choices("expense") ?? LedgerCategory.expenses)
                    } label: {
                        row {
                            Label("分配预算", systemImage: "circle.grid.2x1.fill")
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                            HStack(spacing: 4) {
                                let left = usage.limit - summary.categoryLimits
                                if left == 0 {
                                    Text("已全部分配").foregroundStyle(LedgerStyle.secondary)
                                } else {
                                    Text(left > 0 ? "待分配" : "超出").foregroundStyle(LedgerStyle.secondary)
                                    Text(LedgerMoney.display(abs(left))).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.6)
                                }
                                Image(systemName: "chevron.right").font(.caption)
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .ledgerPress().disabled(store.busy).accessibilityIdentifier("budget.allocate")
                }
                row {
                    LedgerMetric(title: "已用", amount: summary.spent, id: "budget.spent")
                    LedgerMetric(title: "总预算", amount: usage.limit, id: "budget.limit")
                }
                .lineLimit(1).minimumScaleFactor(0.5)
                row {
                    if usage.balance > 0 { dailyLimit(usage, summary: summary) }
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 6) }
                    if summary.spent > 0 { detailsButton(summary) }
                }
                .ledgerMotion(value: usage.balance > 0)
            } else {
                // 没有总预算时先显示真实支出，可复制上期计划时优先提供复制入口。
                row {
                    LedgerMetric(title: unit == .month ? "当月支出" : "当年支出",
                                 amount: summary.spent, id: "budget.spent",
                                 font: .system(.title, design: .rounded, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.5)
                    if summary.spent > 0 { detailsButton(summary) }
                }
                if let source = summary.previous {
                    LimitDisclosure(limits: source, difference: nil)
                        .id(source.period + summary.bookID)
                    if store.allows(.budget) { copyButton(summary, from: source) }
                } else if !summary.categories.isEmpty {
                    Text("已设 \(summary.categories.count) 类预算，尚无总限额")
                        .font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                        .ledgerNumber(Decimal(summary.categories.count))
                        .accessibilityIdentifier("budget.categoryOnly")
                } else {
                    Text("设好总额，就能看到剩余预算和每天可用的钱。")
                        .font(.subheadline).foregroundStyle(LedgerStyle.secondary).lineSpacing(3)
                }
                if store.allows(.budget) { editButton(summary).accessibilityFocused($totalFocused) }
            }
        }
        .padding(18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero(.peach)
        .ledgerMotion(value: summary.total != nil)
        .ledgerMotion(value: summary.previousKey)
        .ledgerMotion(value: summary.spent > 0)
        categoryBudgets(summary)
    }

    private func detailsButton(_ summary: BudgetSummary) -> some View {
        Button {
            detail = ReportDetail(period: summary.period, category: nil, expense: true, bookID: summary.bookID)
        } label: {
            HStack(spacing: 4) {
                Text("消费明细")
                Image(systemName: "chevron.right").font(.caption)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .foregroundStyle(LedgerStyle.accent)
        .accessibilityIdentifier("budget.details")
    }

    @ViewBuilder private func dailyLimit(_ usage: BudgetUsage, summary: BudgetSummary) -> some View {
        let days = summary.remainingDays
        if let daily = usage.dailyAvailable(days: days) {
            DailyMetric(amount: daily, period: summary.period, remainingDays: days)
        } else {
            Text("本期已结束").font(.subheadline).foregroundStyle(LedgerStyle.secondary)
        }
    }

    private func copyButton(_ summary: BudgetSummary, from source: BudgetLimits) -> some View {
        Button {
            Task {
                await store.runSaving {
                    guard source.amounts == BudgetLimits(store.budgets, bookID: summary.bookID, period: source.period).amounts else {
                        throw Failure("上期预算已变化，请重新核对限额。")
                    }
                    let outcome = try await store.copyAndCheckBudgets(bookID: summary.bookID, from: source.period,
                                                                      to: summary.period.key)
                    guard store.currentBook?.id == summary.bookID,
                          ReportPeriod(unit, containing: month)?.key == summary.period.key else { return }
                    switch outcome {
                    case .copied(let message): copyReceipt = LedgerReceipt(message: message)
                    case .refreshed: store.bookNotice = "已同步本期预算，请核对金额。"
                    }
                }
            }
        } label: {
            let waiting = store.saving && store.slowOperation
            let title = unit == .month ? "复制上月预算" : "复制上年预算"
            Label(title, systemImage: "doc.on.doc")
                .opacity(waiting ? 0 : 1)
                .overlay { if waiting { ProgressView().controlSize(.small) } }
                .ledgerMotion(.feedback, value: waiting)
                .accessibilityLabel(waiting ? "正在复制" : title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Capsule())
        }
        .ledgerPrimaryButton()
        .disabled(store.busy)
        .accessibilityIdentifier("budget.copy")
    }

    private func editButton(_ summary: BudgetSummary, category: String? = nil) -> some View {
        let total = category == nil
        let title = summary.total == nil ? "设置总预算" : "编辑"
        let primary = total && summary.total == nil && summary.previousKey == nil
        return Button {
            draft = BudgetDraft(summary: summary, editing: total ? summary.total?.budget : nil, category: category ?? "")
        } label: {
            Label(total ? title : "添加分类", systemImage: total ? "pencil" : "plus")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(maxWidth: total && summary.total == nil ? .infinity : nil, minHeight: primary ? 48 : 44)
                .foregroundStyle(primary ? LedgerStyle.onAccent : LedgerStyle.accent)
                .background {
                    if primary {
                        LedgerKey(shape: Capsule())
                    } else {
                        LedgerGlass(shape: Capsule())
                    }
                }
                .contentShape(Capsule())
        }
        .ledgerPress()
        .disabled(store.busy)
        .accessibilityIdentifier(total ? "budget.total" : "budget.add")
    }

    private func categoryBudgets(_ summary: BudgetSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分类预算").font(.headline)
                Spacer()
                if store.allows(.budget), let first = summary.availableCategories.first {
                    editButton(summary, category: first)
                }
            }
            if summary.limits.categories.contains(where: { ExpensePath($0.category).child != nil })
                || store.workspace?.catalog?.contains(where: { $0.scope == "expense" && $0.parts.count == 2 }) == true {
                Text("一级预算包含二级支出和未细分的旧账。已设一级限额时，二级限额不重复计入合计。")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
            if summary.categories.isEmpty {
                Text("可单独为餐饮、购物等分类设上限，不会加到总预算里。")
                    .font(.subheadline).foregroundStyle(LedgerStyle.secondary).lineSpacing(3)
            } else {
                if let excess = summary.limits.excess {
                    LimitDisclosure(limits: summary.limits, difference: excess)
                        .id(summary.period.key + summary.bookID)
                }
                let differences = summary.limits.childExcess
                ForEach(differences.keys.sorted(), id: \.self) { name in
                    if let difference = differences[name] {
                        Text("「\(name)」二级限额之和比一级高 " + LedgerMoney.display(difference))
                            .font(.footnote).foregroundStyle(LedgerStyle.coral)
                    }
                }
                ForEach(summary.categories) { usage in
                    category(usage, in: summary)
                        .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .ledgerPanel()
        .ledgerMotion(value: summary.categories.map(\.id))
        .ledgerMotion(value: summary.limits.excess != nil)
    }

    private func category(_ usage: BudgetUsage, in summary: BudgetSummary) -> some View {
        let name = usage.budget.category
        return VStack(spacing: 6) {
            let row = typeSize.ledgerRow(spacing: 8)
            row {
                HStack(spacing: 10) {
                    CategoryIcon(category: name)
                    Text(name).font(.headline)
                }
                if !typeSize.isAccessibilitySize { Spacer() }
                HStack(spacing: 8) {
                    if store.allows(.budget) {
                        Button {
                            draft = BudgetDraft(summary: summary, editing: usage.budget)
                        } label: {
                            Text("编辑").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .disabled(store.busy)
                        .accessibilityIdentifier("budget.category.\(name)")
                    }
                    if usage.spent > 0 {
                        Button {
                            detail = ReportDetail(period: summary.period, category: name, expense: true, bookID: summary.bookID)
                        } label: {
                            Text("明细").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("查看\(name)消费明细")
                        .accessibilityIdentifier("budget.details.\(name)")
                    }
                }
                .ledgerPress()
                .ledgerMotion(.feedback, value: usage.spent > 0)
                .foregroundStyle(LedgerStyle.accent)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            BudgetProgress(usage: usage)
            row {
                Text("已用 \(LedgerMoney.display(usage.spent)) / \(LedgerMoney.display(usage.limit))")
                    .ledgerReplacement([usage.spent, usage.limit])
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                Text((usage.exceeded ? "超支 " : "剩余 ") + LedgerMoney.display(abs(usage.balance)))
                    .foregroundStyle(usage.exceeded ? LedgerStyle.coral : LedgerStyle.accent)
                    .ledgerReplacement(usage.balance)
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// 复制前和限额差异提醒共享同一份清单。默认收起，金额变化时随快照同步。
private struct LimitDisclosure: View {
    let limits: BudgetLimits
    let difference: Decimal?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(LedgerMotion.reveal.animation(reduceMotion: reduceMotion)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if let difference {
                        Text("分类限额合计比总预算高 \(LedgerMoney.display(difference))")
                            .ledgerNumber(difference)
                    } else {
                        Text("预览 \(limits.period) 的预算")
                    }
                    Spacer(minLength: 0)
                    LedgerChevron(expanded: expanded).font(.caption.bold())
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(LedgerStyle.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .ledgerPress()
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .accessibilityIdentifier(difference == nil ? "budget.preview" : "budget.checkLimits")
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    let total = limits.total.map { Decimal($0.amount) }
                    LabeledContent("总预算", value: total.map(LedgerMoney.display) ?? "未设置")
                        .ledgerNumber(total)
                    if !limits.categories.isEmpty {
                        let sum = limits.categorySum
                        LabeledContent("分类限额合计", value: LedgerMoney.display(sum))
                            .ledgerNumber(sum)
                        if limits.categories.contains(where: { ExpensePath($0.category).child != nil }) {
                            Text("有一级限额时，其二级限额不重复相加。").font(.footnote)
                        }
                        ForEach(limits.categories) { item in
                            LabeledContent(item.category, value: LedgerMoney.display(Decimal(item.amount)))
                                .ledgerNumber(Decimal(item.amount))
                                .foregroundStyle(LedgerStyle.secondary)
                        }
                    }
                    if difference != nil {
                        Text("这是限额之间的差额，不代表实际消费超支。").font(.footnote)
                            .foregroundStyle(LedgerStyle.secondary)
                    }
                }
                .transition(.ledgerReveal)
            }
        }
        .font(.subheadline.monospacedDigit())
    }
}

private struct BudgetProgress: View {
    let usage: BudgetUsage

    var body: some View {
        let ratio = usage.ratio
        HStack(spacing: 10) {
            ProgressView(value: min(1, NSDecimalNumber(decimal: ratio).doubleValue))
                .tint(usage.tone)
                .ledgerMotion(value: ratio)
                .accessibilityHidden(true)
            Text(ratio, format: .percent.precision(.fractionLength(0...1)))
                .font(.subheadline.monospacedDigit().weight(.medium))
                .ledgerNumber(ratio)
                .accessibilityLabel("预算使用率")
                .accessibilityValue(ratio.formatted(.percent.precision(.fractionLength(0...1))))
        }
    }
}
