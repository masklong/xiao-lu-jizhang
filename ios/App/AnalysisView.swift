import SwiftUI

struct AnalysisView: View {
    @EnvironmentObject private var store: Store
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
        .background(LedgerStyle.paper)
        .refreshable { await store.refresh() }
        .sheet(item: $detail) { ReportEntries(detail: $0) }
        .onChange(of: store.currentBook?.id) { _, _ in detail = nil }
    }

    @ViewBuilder private func breakdown(_ report: AnalysisReport) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                kindButton(true)
                kindButton(false)
            }
            HStack(spacing: 12) {
                metric(expense ? "总支出" : "总收入", amount: report.total, identifier: "analysis.total")
                metric("日均 · \(report.period.days) 天", amount: report.average, identifier: "analysis.average")
            }
        }
        .padding(16)
        .background(LedgerStyle.forest, in: RoundedRectangle(cornerRadius: 24))
        if report.entries.isEmpty {
            ContentUnavailableView(expense ? "这段时间没有支出" : "这段时间没有收入",
                                   systemImage: "chart.bar", description: Text("试试切换时间或收支类型"))
        } else {
            // 切换周期、类型或账本后清空选点，保留用户选择的图表样式。
            AnalysisTrend(points: report.trend, unit: unit, bars: $bars)
                .id("\(store.currentBook?.id ?? "")-\(report.period.key)-\(unit.rawValue)-\(expense)")
            VStack(alignment: .leading, spacing: 12) {
                Text(expense ? "支出分类" : "收入分类").font(.headline)
                CategoryDistribution(categories: report.categories)
                Divider()
                ForEach(report.categories) { category in
                    ranking(category, period: report.period)
                }
            }
            .padding(16)
            .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 22))
        }
    }

    private func metric(_ title: String, amount: Decimal, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.83))
            Text(LedgerMoney.display(amount))
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .accessibilityIdentifier(identifier)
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
                .font(.headline)
                .foregroundStyle(selected ? LedgerStyle.forest : .white)
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(selected ? LedgerStyle.honey : .white.opacity(0.12), in: Capsule())
        }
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
                    VStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Text(category.id).font(.headline)
                            Text(category.share < 0.001 ? "<0.1%" : category.share.formatted(.percent.precision(.fractionLength(0...1))))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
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

    private var prefix: String { budget ? "budget" : "analysis" }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(budget ? [.month, .year] : ReportPeriod.Unit.allCases, id: \.self) { value in
                    Button {
                        unit = value
                    } label: {
                        Text(budget ? "\(value.title)预算" : value.title)
                            .font(.headline)
                            .foregroundStyle(value == unit ? LedgerStyle.forest : LedgerStyle.ink)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(value == unit ? LedgerStyle.honey : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .accessibilityAddTraits(value == unit ? .isSelected : [])
                    .accessibilityIdentifier("\(prefix).\(value.rawValue)")
                }
            }
            .padding(4)
            .background(LedgerStyle.surface, in: Capsule())
            HStack(spacing: 6) {
                arrow(-1)
                Button {
                    date = Date()
                } label: {
                    Text(period?.title ?? "返回当前日期")
                        .font(.headline.monospacedDigit())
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
                .font(.headline)
                .foregroundStyle(LedgerStyle.ink)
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
                    ForEach(entries) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.category).font(.headline)
                                Spacer()
                                Text(LedgerMoney.display(Decimal(item.amount)))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                            }
                            Text([item.date, item.author ?? "", item.note].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LedgerStyle.paper)
            .navigationTitle((detail.category ?? "") + (detail.expense ? "支出明细" : "收入明细"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("完成") { dismiss() }.accessibilityIdentifier("report.done")
            }
        }
    }
}
