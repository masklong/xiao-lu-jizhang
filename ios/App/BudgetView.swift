import SwiftUI

struct BudgetView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    @State private var unit = ReportPeriod.Unit.month
    @State private var draft: BudgetDraft?
    @State private var detail: ReportDetail?
    @State private var pendingCopies: [String: String] = [:]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                let period = ReportPeriod(unit, containing: month)
                PeriodControls(date: $month, unit: $unit, period: period, budget: true)
                if let period, let book = store.currentBook {
                    content(BudgetSummary(entries: store.entries, budgets: store.budgets, bookID: book.id, period: period))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .refreshable { await store.refresh() }
        .sheet(item: $draft) { BudgetEditor(draft: $0) }
        .sheet(item: $detail) { ReportEntries(detail: $0) }
        .onChange(of: store.currentBook?.id) { _, _ in
            draft = nil
            detail = nil
        }
    }

    @ViewBuilder private func content(_ summary: BudgetSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("总预算").font(.headline)
                Spacer()
                Button {
                    draft = BudgetDraft(summary: summary, editing: summary.total?.budget)
                } label: {
                    Label(summary.total == nil ? "设置总预算" : "编辑", systemImage: "pencil")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .foregroundStyle(LedgerStyle.ink)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .ledgerGlass(in: Capsule(), tint: LedgerStyle.honey.opacity(0.26))
                .disabled(store.busy)
                .accessibilityIdentifier("budget.total")
            }
            if let usage = summary.total {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .lastTextBaseline))
                layout {
                    Text(usage.exceeded ? "超支" : "剩余").font(.subheadline.weight(.medium))
                    Text(LedgerMoney.display(abs(usage.balance)))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(usage.exceeded ? Color.red : LedgerStyle.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .accessibilityIdentifier("budget.remaining")
                }
                BudgetProgress(usage: usage)
            }
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
            row {
                metric("已用", amount: summary.spent, identifier: "budget.spent")
                if let usage = summary.total {
                    metric("预算", amount: usage.limit, identifier: "budget.limit")
                }
            }
            Divider()
            row {
                dailyLimit(summary)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 6) }
                Button {
                    detail = ReportDetail(period: summary.period, category: nil, expense: true)
                } label: {
                    HStack(spacing: 4) {
                        Text("消费明细")
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(LedgerStyle.accent)
                .accessibilityIdentifier("budget.details")
            }
        }
        .padding(18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero()
        if let source = summary.previousKey {
            copyButton(summary, from: source)
        }
        categoryBudgets(summary)
        Text("月预算和年预算各自计算。总预算覆盖所有支出，分类预算用于单独控制各类开销。")
            .font(.footnote)
            .foregroundStyle(LedgerStyle.ink.opacity(0.72))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }

    private func metric(_ title: String, amount: Decimal, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(LedgerStyle.ink.opacity(0.76))
            Text(LedgerMoney.display(amount))
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func dailyLimit(_ summary: BudgetSummary) -> some View {
        if let usage = summary.total {
            if let daily = usage.dailyAvailable(days: summary.remainingDays) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("剩 \(summary.remainingDays) 天").font(.footnote).foregroundStyle(LedgerStyle.ink.opacity(0.76))
                    Text("日均可用 \(LedgerMoney.display(daily))")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .accessibilityIdentifier("budget.daily")
                }
            } else {
                Text("本期已结束").font(.subheadline)
            }
        } else {
            Text("设置后可查看日均可用额度")
                .font(.subheadline).foregroundStyle(LedgerStyle.ink.opacity(0.76))
        }
    }

    private func copyButton(_ summary: BudgetSummary, from source: String) -> some View {
        Button {
            Task {
                await store.run {
                    guard store.currentBook?.id == summary.bookID else { throw Failure("账本已切换，请重新选择预算") }
                    // 相同账本、目标周期的一次复制若响应丢失，重试仍使用同一标识。
                    let key = summary.bookID + "/" + summary.period.key
                    let id = pendingCopies[key] ?? UUID().uuidString.lowercased()
                    pendingCopies[key] = id
                    try await store.copyBudgets(id: id, bookId: summary.bookID, sourcePeriod: source, period: summary.period.key)
                    pendingCopies[key] = nil
                }
            }
        } label: {
            Label("复制\(unit == .month ? "上月" : "上年")预算（\(source)）", systemImage: "doc.on.doc")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(LedgerStyle.accent)
        .ledgerGlass(in: Capsule())
        .disabled(store.busy)
        .accessibilityIdentifier("budget.copy")
    }

    private func categoryBudgets(_ summary: BudgetSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分类预算").font(.headline)
                Spacer()
                if let first = summary.availableCategories.first {
                    Button {
                        draft = BudgetDraft(summary: summary, category: first)
                    } label: {
                        Label("添加分类", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .foregroundStyle(LedgerStyle.accent)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .ledgerGlass(in: Capsule())
                    .disabled(store.busy)
                    .accessibilityIdentifier("budget.add")
                }
            }
            if summary.categories.isEmpty {
                Text("还没有分类预算，可为餐饮、购物等设置限额。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                if let total = summary.total, summary.categoryLimits > total.limit {
                    Label("分类预算合计超过总预算", systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(LedgerStyle.accent)
                }
                ForEach(summary.categories) { usage in
                    Divider()
                    category(usage, in: summary)
                }
            }
        }
        .padding(16)
        .ledgerPanel()
    }

    private func category(_ usage: BudgetUsage, in summary: BudgetSummary) -> some View {
        let name = usage.budget.category
        return VStack(spacing: 6) {
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
            row {
                HStack(spacing: 10) {
                    CategoryIcon(category: name)
                    Text(name).font(.headline)
                }
                if !typeSize.isAccessibilitySize { Spacer() }
                HStack(spacing: 8) {
                    Button {
                        draft = BudgetDraft(summary: summary, editing: usage.budget)
                    } label: {
                        Text("编辑").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(store.busy)
                    .accessibilityIdentifier("budget.category.\(name)")
                    Button {
                        detail = ReportDetail(period: summary.period, category: name, expense: true)
                    } label: {
                        Text("明细").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("budget.details.\(name)")
                }
                .buttonStyle(.plain)
                .foregroundStyle(LedgerStyle.accent)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            BudgetProgress(usage: usage)
            row {
                Text("已用 \(LedgerMoney.display(usage.spent)) / \(LedgerMoney.display(usage.limit))")
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                Text((usage.exceeded ? "超支 " : "剩余 ") + LedgerMoney.display(abs(usage.balance)))
                    .foregroundStyle(usage.exceeded ? Color.red : LedgerStyle.accent)
            }
            .font(.footnote)
            .minimumScaleFactor(0.75)
        }
    }
}

private struct BudgetProgress: View {
    let usage: BudgetUsage

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: min(1, NSDecimalNumber(decimal: usage.ratio).doubleValue))
                .tint(usage.exceeded ? .orange : LedgerStyle.accent)
                .accessibilityHidden(true)
            Text(usage.ratio, format: .percent.precision(.fractionLength(0...1)))
                .font(.subheadline.monospacedDigit().weight(.medium))
                .accessibilityLabel("预算使用率")
                .accessibilityValue(usage.ratio.formatted(.percent.precision(.fractionLength(0...1))))
        }
    }
}
