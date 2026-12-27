import SwiftUI

struct AnalysisView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    @State private var unit = ReportPeriod.Unit.month
    @State private var expense = true
    @State private var bars = false
    @State private var detail: ReportDetail?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                let period = ReportPeriod(unit, containing: month)
                PeriodControls(date: $month, unit: $unit, period: period, budget: false)
                if let period {
                    breakdown(AnalysisReport(entries: store.entries, period: period, expense: expense))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .refreshable { await store.refresh() }
        .sheet(item: $detail) { ReportEntries(detail: $0) }
        .onChange(of: store.currentBook?.id) { _, _ in detail = nil }
    }

    @ViewBuilder private func breakdown(_ report: AnalysisReport) -> some View {
        VStack(spacing: 16) {
            LedgerGlassGroup(spacing: 4) {
                let controls = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                controls {
                    HStack(spacing: 4) {
                        kindButton(true)
                        kindButton(false)
                    }
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if !report.entries.isEmpty {
                        AnalysisChartMode(bars: $bars)
                    }
                }
            }
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                metric(expense ? "总支出" : "总收入", amount: report.total, primary: true)
                metric("日均 · \(report.period.days) 天", amount: report.average, primary: false)
            }
            if !report.entries.isEmpty {
                // 切换周期、类型或账本后清空选点，保留用户选择的图表样式。
                AnalysisTrend(points: report.trend, unit: unit, bars: bars)
                    .id("\(store.currentBook?.id ?? "")-\(report.period.key)-\(unit.rawValue)-\(expense)")
            }
        }
        .padding(18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero()
        if report.entries.isEmpty {
            ContentUnavailableView(expense ? "这段时间没有支出" : "这段时间没有收入",
                                   systemImage: "chart.bar", description: Text("试试切换时间或收支类型"))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(expense ? "支出分类" : "收入分类").font(.headline)
                CategoryDistribution(categories: report.categories)
                Divider()
                ForEach(report.categories) { category in
                    ranking(category, period: report.period)
                }
            }
            .padding(16)
            .ledgerPanel()
        }
    }

    private func metric(_ title: String, amount: Decimal, primary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(LedgerStyle.ink.opacity(0.76))
            Text(LedgerMoney.display(amount))
                .font(.system(primary ? .title : .title2, design: .rounded, weight: primary ? .bold : .semibold))
                .accessibilityIdentifier(primary ? "analysis.total" : "analysis.average")
        }
        .lineLimit(1)
        .minimumScaleFactor(0.45)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func kindButton(_ spending: Bool) -> some View {
        let selected = expense == spending
        return Button {
            expense = spending
        } label: {
            Text(spending ? "支出" : "收入")
                .font(.subheadline.weight(selected ? .bold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .ledgerSelection(selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(spending ? "analysis.expense" : "analysis.income")
    }

    private func ranking(_ category: CategoryTotal, period: ReportPeriod) -> some View {
        VStack {
            Button {
                detail = ReportDetail(period: period, category: category.id, expense: expense)
            } label: {
                HStack(spacing: 10) {
                    CategoryIcon(category: category.id)
                    VStack(alignment: .leading, spacing: 8) {
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 6))
                        layout {
                            Text(category.id).font(.headline)
                            Text(category.share < 0.001 ? "<0.1%" : category.share.formatted(.percent.precision(.fractionLength(0...1))))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                            Text(LedgerMoney.display(category.amount))
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        ProgressView(value: NSDecimalNumber(decimal: category.share).doubleValue)
                            .tint(LedgerCategory.appearance(category.id).color)
                            .accessibilityHidden(true)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("analysis.category.\(category.id)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stats.\(expense ? "expense" : "income").\(category.id)")
    }
}

// 两个板块使用相同的周期切换方式。点日期可直接回到当前周期。
struct PeriodControls: View {
    @Binding var date: Date
    @Binding var unit: ReportPeriod.Unit
    let period: ReportPeriod?
    let budget: Bool
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var prefix: String { budget ? "budget" : "analysis" }

    var body: some View {
        VStack(spacing: 2) {
            LedgerGlassGroup(spacing: 0) {
                HStack(spacing: 2) {
                    ForEach(budget ? [.month, .year] : ReportPeriod.Unit.allCases, id: \.self) { value in
                        Button {
                            unit = value
                        } label: {
                            Text(budget ? "\(value.title)预算" : value.title)
                                .font(.subheadline.weight(value == unit ? .bold : .medium))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .ledgerSelection(value == unit, in: selection)
                        .accessibilityAddTraits(value == unit ? .isSelected : [])
                        .accessibilityIdentifier("\(prefix).\(value.rawValue)")
                    }
                }
                .animation(reducedMotion ? nil : .smooth(duration: 0.26), value: unit)
            }
            .padding(3)
            .background(LedgerStyle.ink.opacity(0.06), in: Capsule())
            HStack(spacing: 6) {
                arrow(-1)
                Button {
                    date = Date()
                } label: {
                    Text(period?.title ?? "返回当前日期")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(LedgerStyle.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityHint("回到当前周期")
                .accessibilityIdentifier("\(prefix).current")
                arrow(1)
            }
        }
    }

    private func arrow(_ step: Int) -> some View {
        let next = period?.shifted(step, from: date)
        return Button {
            if let next { date = next }
        } label: {
            Label(step < 0 ? "上一期" : "下一期", systemImage: step < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(next == nil)
        .accessibilityIdentifier(step < 0 ? "\(prefix).previous" : "\(prefix).next")
    }
}

struct ReportDetail: Identifiable {
    let id = UUID()
    let period: ReportPeriod
    let category: String?
    let expense: Bool
}

struct ReportEntries: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let detail: ReportDetail

    var body: some View {
        let entries = detail.period.filter(store.entries, expense: detail.expense)
            .filter { detail.category == nil || $0.category == detail.category }
            .sorted { $0.date > $1.date }
        NavigationStack {
            List {
                Section(detail.period.title) {
                    if entries.isEmpty {
                        Text("这段时间暂无记录").foregroundStyle(.secondary)
                    }
                    ForEach(entries) { row($0) }
                }
                .listRowBackground(LedgerRowBackground())
            }
            .scrollContentBackground(.hidden)
            .ledgerScene()
            .navigationTitle((detail.category ?? "") + (detail.expense ? "支出明细" : "收入明细"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("完成") { dismiss() }.accessibilityIdentifier("report.done")
            }
        }
    }

    private func row(_ item: Entry) -> some View {
        HStack(spacing: 12) {
            CategoryIcon(category: item.category)
            VStack(alignment: .leading, spacing: 5) {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Text(item.category).font(.headline)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Text(LedgerMoney.display(Decimal(item.amount)))
                        .font(.system(.headline, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(item.expense ? LedgerStyle.ink : LedgerStyle.accent)
                }
                Text([item.date, item.author ?? "", item.note].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}
