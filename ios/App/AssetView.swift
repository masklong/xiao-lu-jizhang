import SwiftUI
import Charts

extension AssetKind {
    static func tint(_ kind: String) -> Color {
        switch kind {
        case "cash": return LedgerStyle.accent
        case "bank": return .blue
        case "wallet": return .orange
        case "investment": return .indigo
        case "receivable": return .cyan
        case "credit": return .purple
        case "loan": return .pink
        default: return .gray
        }
    }
}

struct AssetKindIcon: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let kind: String
    var selected = false

    var body: some View {
        let tint = AssetKind.tint(kind)
        let foreground = contrast == .increased ? LedgerStyle.ink : tint
        Image(systemName: AssetKind.symbol(kind))
            .font(.headline)
            .foregroundStyle(selected ? LedgerStyle.forest : foreground)
            .frame(width: 42, height: 42)
            .background(selected ? LedgerStyle.honey : tint.opacity(0.12), in: Circle())
            .overlay {
                if selected { Circle().strokeBorder(LedgerStyle.ink, lineWidth: 2) }
            }
            .accessibilityHidden(true)
    }
}

// 玻璃只用于操作层。大字号改为纵向排列，保留完整的操作名称。
struct AssetActionStrip<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        LedgerGlassGroup(spacing: 6) {
            layout { content }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 3, bottom: 6, trailing: 3))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

struct AssetShortcut: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let symbol: String
    let id: String
    var enabled = true
    var compact = false
    let action: () -> Void

    var body: some View {
        let horizontal = compact || typeSize.isAccessibilitySize
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 6))
        Button(action: action) {
            layout {
                Image(systemName: symbol)
                    .font(horizontal ? .headline : .title3.weight(.semibold))
                    .foregroundStyle(enabled ? LedgerStyle.accent : .secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(enabled ? LedgerStyle.ink : .secondary)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: horizontal ? 48 : 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .ledgerGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: enabled)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }
}

struct AssetView: View {
    @EnvironmentObject private var store: Store
    @SceneStorage("asset.amountsHidden") private var hidden = false
    @State private var panel: AssetPanel?

    var body: some View {
        let summary = AssetSummary(accounts: store.accounts, entries: store.allEntries, movements: store.movements)
        let active = store.accounts.filter { !$0.archived }
        let archived = store.accounts.filter(\.archived)
        List {
            Section {
                AssetCard(summary: summary, hidden: $hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                AssetActionStrip {
                    AssetShortcut(title: "添加账户", symbol: "plus.circle.fill", id: "assets.add") {
                        panel = .edit(nil)
                    }
                    AssetShortcut(title: "转账还款", symbol: "arrow.left.arrow.right", id: "assets.transfer",
                                  enabled: active.count >= 2) {
                        panel = .transfer(nil)
                    }
                    AssetShortcut(title: "资产分析", symbol: "chart.pie.fill", id: "assets.analysis") {
                        panel = .analysis
                    }
                }
                .disabled(store.busy)
            } footer: {
                if active.count < 2 {
                    Text("添加两个可用账户后，即可记录转账或还款。")
                }
            }
            if store.accounts.isEmpty {
                ContentUnavailableView("添加你的第一个账户", systemImage: "wallet.pass.fill",
                                       description: Text("从现金、储蓄卡或信用卡开始。记账时选择账户，余额会随收支更新。"))
                    .listRowBackground(Color.clear)
            }
            ForEach(LedgerAccount.kinds, id: \.self) { kind in
                accountSection(AssetKind.title(kind), accounts: active.filter { $0.kind == kind }, summary: summary)
            }
            accountSection("已归档", accounts: archived, summary: summary)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .refreshable { await store.refresh() }
        .sheet(item: $panel) { AssetSheet(panel: $0, hidden: $hidden) }
        .reportErrors(store)
    }

    @ViewBuilder private func accountSection(_ title: String, accounts: [LedgerAccount], summary: AssetSummary) -> some View {
        if !accounts.isEmpty {
            Section(title) {
                ForEach(accounts) { account in
                    if let balance = summary.balances[account.id] {
                        Button {
                            panel = .detail(account.id)
                        } label: {
                            HStack(spacing: 12) {
                                AssetKindIcon(kind: account.kind)
                                ViewThatFits(in: .horizontal) {
                                    HStack {
                                        accountName(account).fixedSize()
                                        Spacer()
                                        AssetAmount(balance: balance, hidden: hidden).fixedSize()
                                    }
                                    VStack(alignment: .leading, spacing: 5) {
                                        accountName(account)
                                        AssetAmount(balance: balance, hidden: hidden)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption.bold())
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(LedgerStyle.ink)
                        .buttonStyle(.plain)
                        .disabled(store.busy)
                        .accessibilityIdentifier("assets.account.\(account.id)")
                    }
                }
                .listRowBackground(LedgerRowBackground())
            }
        }
    }

    private func accountName(_ account: LedgerAccount) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(account.name).font(.headline)
            if !account.included {
                Text("不计入总额").font(.caption).foregroundStyle(.secondary)
            } else if account.archived {
                Text("仍计入总额").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct AssetAmount: View {
    let balance: Decimal
    let hidden: Bool
    var font: Font = .headline

    var body: some View {
        let prefix = balance < 0 ? "欠款 " : ""
        Text(hidden ? "••••••" : prefix + LedgerMoney.display(abs(balance)))
            .font(font.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }
}

private struct AssetCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: AssetSummary
    @Binding var hidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    Text("全家共享 · 所有账本").font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "person.2.fill")
                        .font(.caption)
                        .foregroundStyle(LedgerStyle.forest)
                        .frame(width: 30, height: 30)
                        .background(LedgerStyle.honey, in: Circle())
                }
                Spacer()
                AssetVisibilityButton(hidden: $hidden)
                    .buttonStyle(.plain)
                    .ledgerGlass(in: Circle())
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("家庭净资产").font(.subheadline)
                Text(hidden ? "••••••" : LedgerMoney.display(summary.net))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .accessibilityIdentifier("assets.net")
            }
            Divider()
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                metric("总资产", summary.assets, "assets.total")
                metric("总负债", summary.debt, "assets.debt")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.45)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero()
    }

    private func metric(_ title: String, _ amount: Decimal, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline)
            Text(hidden ? "••••••" : LedgerMoney.display(amount))
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AssetVisibilityButton: View {
    @Binding var hidden: Bool

    var body: some View {
        Button {
            hidden.toggle()
        } label: {
            Label(hidden ? "显示金额" : "隐藏金额", systemImage: hidden ? "eye.slash" : "eye")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("assets.hide")
    }
}

private enum AssetMetric: String, CaseIterable {
    case net = "净资产"
    case assets = "总资产"
    case debt = "总负债"

    func points(_ summary: AssetSummary) -> [AssetSlice] {
        switch self {
        case .net: return summary.trend
        case .assets: return summary.assetTrend
        case .debt: return summary.debtTrend
        }
    }
}

private struct AssetAnalysis: View {
    @EnvironmentObject private var store: Store
    @Binding var hidden: Bool
    @State private var showingDebt = false
    @State private var metric = AssetMetric.net

    var body: some View {
        let summary = AssetSummary(accounts: store.accounts, entries: store.allEntries, movements: store.movements)
        List {
            if hidden {
                ContentUnavailableView("金额已隐藏", systemImage: "eye.slash",
                                       description: Text("轻点上方眼睛图标查看资产分析"))
                    .listRowBackground(Color.clear)
            } else {
                composition(summary).listRowBackground(LedgerRowBackground())
                trend(summary).listRowBackground(LedgerRowBackground())
            }
        }
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .navigationTitle("资产分析")
        .toolbar { ToolbarItem(placement: .topBarLeading) { AssetVisibilityButton(hidden: $hidden) } }
        .refreshable { await store.refresh() }
    }

    private func composition(_ summary: AssetSummary) -> some View {
        let parts = showingDebt ? summary.debtComposition : summary.composition
        let total = showingDebt ? summary.debt : summary.assets
        return Section {
            Picker("构成", selection: $showingDebt) {
                Text("资产构成").tag(false)
                Text("负债构成").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("assets.composition")
            if parts.isEmpty {
                Text(showingDebt ? "当前计入的账户没有负债" : "暂时没有计入总额的正余额账户")
                    .foregroundStyle(.secondary)
            } else {
                Chart(parts) { part in
                    SectorMark(angle: .value("金额", NSDecimalNumber(decimal: part.amount).doubleValue),
                               innerRadius: .ratio(0.72), angularInset: 1)
                        .foregroundStyle(AssetKind.tint(part.id))
                }
                .frame(height: 168)
                .accessibilityHidden(true)
                .overlay {
                    VStack(spacing: 3) {
                        Text(showingDebt ? "总负债" : "总资产").font(.caption).foregroundStyle(.secondary)
                        Text(LedgerMoney.display(total))
                            .font(.subheadline.monospacedDigit().bold())
                            .foregroundStyle(LedgerStyle.ink)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: 104)
                    .accessibilityElement(children: .combine)
                }
                ForEach(parts) { part in
                    HStack {
                        Circle().fill(AssetKind.tint(part.id)).frame(width: 10, height: 10)
                        Text(AssetKind.title(part.id))
                        Text((part.amount / total).formatted(.percent.precision(.fractionLength(0...1))))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(LedgerMoney.display(part.amount)).monospacedDigit()
                            .accessibilityIdentifier("assets.slice." + part.id)
                    }
                    .lineLimit(1).minimumScaleFactor(0.55)
                }
            }
        } footer: {
            Text("按当前计入的账户分类汇总，正余额计为资产，负余额计为负债。")
        }
    }

    private func trend(_ summary: AssetSummary) -> some View {
        let points = Array(metric.points(summary).suffix(6))
        return Section {
            Picker("趋势指标", selection: $metric) {
                ForEach(AssetMetric.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("assets.trend")
            if points.isEmpty {
                Text("选择账户记账后，就能看到变化").foregroundStyle(.secondary)
            } else {
                Chart(points) { point in
                    LineMark(x: .value("记账月", point.id),
                             y: .value("金额", NSDecimalNumber(decimal: point.amount).doubleValue))
                        .symbol(.circle)
                        .foregroundStyle(metric == .debt ? Color.orange : LedgerStyle.accent)
                }
                .chartXAxis {
                    AxisMarks { value in
                        AxisValueLabel {
                            if let month = value.as(String.self) { Text(String(month.suffix(5))).font(.caption2) }
                        }
                    }
                }
                .chartYAxis(.hidden)
                .frame(height: 130)
                .accessibilityHidden(true)
                ForEach(points.reversed()) { point in
                    LabeledContent(point.id, value: LedgerMoney.display(point.amount))
                        .monospacedDigit().minimumScaleFactor(0.55)
                        .accessibilityIdentifier("assets.point." + point.id)
                }
            }
        } header: {
            Text(metric.rawValue + "变化")
        } footer: {
            Text("从期初余额出发，按当前计入的账户和记账日期回算，展示最近六个有记录月份的月末金额。")
        }
    }
}

enum AssetPanel: Identifiable {
    case detail(String)
    case edit(LedgerAccount?)
    case transfer(LedgerAccount?)
    case adjustment(LedgerAccount, Decimal)
    case analysis

    var id: String {
        switch self {
        case .detail(let id): return "detail." + id
        case .edit(let account): return "edit." + (account?.id ?? "new")
        case .transfer: return "transfer"
        case .adjustment: return "adjustment"
        case .analysis: return "analysis"
        }
    }
}

struct AssetSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let panel: AssetPanel
    @Binding var hidden: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch panel {
                case .detail(let id):
                    AssetDetail(id: id, hidden: $hidden)
                        .toolbar { done }
                case .edit(let account):
                    AssetAccountEditor(account: account)
                case .transfer(let preferred):
                    AssetMovementEditor(accounts: store.accounts, preferred: preferred, hidden: hidden)
                case .adjustment(let account, let balance):
                    AssetMovementEditor(accounts: store.accounts, preferred: account, balance: balance, hidden: hidden)
                case .analysis:
                    AssetAnalysis(hidden: $hidden)
                        .toolbar { done }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .disabled(store.busy)
        }
        .interactiveDismissDisabled(store.busy)
        .reportErrors(store)
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("完成") { dismiss() }
                .disabled(store.busy)
                .accessibilityIdentifier("account.done")
        }
    }
}
