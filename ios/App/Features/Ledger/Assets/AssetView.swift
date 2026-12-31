import SwiftUI
import Charts

struct AssetKindIcon: View {
    @EnvironmentObject private var store: Store
    @Environment(\.colorSchemeContrast) private var contrast
    let kind: String
    var selected = false

    var body: some View {
        let style = AssetKind.appearance(kind)
        let foreground = contrast == .increased ? LedgerStyle.ink : style.color
        CatalogMark(artwork: store.accountIcon(kind), fallback: style.symbol)
            .font(.headline)
            .ledgerSymbol(kind)
            .foregroundStyle(selected ? LedgerStyle.onAccent : foreground)
            .frame(width: 42, height: 42)
            .ledgerDisc(tone: style.color, selected: selected)
            .accessibilityHidden(true)
    }
}

// 一组账户操作共用一块内容面。大字号改为纵向排列，保留完整名称。
struct AssetActionStrip<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout { content }
            .padding(6)
            .background { LedgerPaper(radius: 28, raised: false) }
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct AssetShortcut: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let symbol: String
    let id: String
    var compact = false
    let action: () -> Void

    var body: some View {
        let horizontal = compact || typeSize >= .xxLarge
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 6))
        Button(action: action) {
            layout {
                Image(systemName: symbol)
                    .font(horizontal ? .headline : .title3.weight(.semibold))
                    .foregroundStyle(LedgerStyle.accent)
                    .frame(width: 34, height: 34)
                    .ledgerDisc(tone: LedgerTone.lilac.face)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LedgerStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: horizontal ? 48 : 72)
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityIdentifier(id)
    }
}

struct AssetView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("asset.amountsHidden") private var hidden = false
    @State private var panel: AssetPanel?
    @State private var reviewingInclusion = false
    @State private var presentedAccountID: String?
    @State private var showingArchived = false
    @AccessibilityFocusState private var addFocused: Bool

    var body: some View {
        let summary = store.assetSummary
        // 归档账户单独成组，不能作为新转账的来源或目标。
        let groups = Dictionary(grouping: store.accounts) { $0.archived ? nil : $0.kind }
        let archived = groups[nil] ?? []
        let canTransfer = store.accounts.count - archived.count >= 2
        let allExcluded = !store.accounts.isEmpty && !store.accounts.contains(where: \.included)
        List {
            if store.accounts.isEmpty {
                VStack(spacing: 22) {
                    // 快照已核验全部引用，没有账户时家庭流水必然都未关联。
                    let count = store.allEntries.count
                    LedgerEmptyState(symbol: "wallet.pass", title: "从一个常用账户开始",
                                     message: count == 0 ? "填个简称和期初余额。以后记账时选中它，余额会自动更新。"
                                        : "全家共 \(count)\u{00a0}笔流水未关联账户，只计入收支。添加账户后，旧流水不会自动计入余额。")
                        .accessibilityIdentifier("assets.unlinked")
                    if store.allows(.write) {
                        Button {
                            panel = .edit(nil)
                        } label: {
                            Label("添加账户", systemImage: "plus").frame(maxWidth: .infinity)
                        }
                        .ledgerPrimaryButton()
                        .disabled(store.busy)
                        .accessibilityIdentifier("assets.add")
                        .accessibilityFocused($addFocused)
                    }
                }
                .padding(.vertical, 30)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    Group {
                        if allExcluded { inclusionReview }
                        else {
                            AssetCard(summary: summary, hidden: $hidden) { id in
                                presentedAccountID = id
                                panel = .detail(id)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    AssetActionStrip {
                        if store.allows(.write) {
                            AssetShortcut(title: "添加账户", symbol: "plus.circle.fill", id: "assets.add") {
                                panel = .edit(nil)
                            }
                            .accessibilityFocused($addFocused)
                        }
                        if canTransfer && store.allows(.write) {
                            AssetShortcut(title: "转账还款", symbol: "arrow.left.arrow.right", id: "assets.transfer") {
                                panel = .transfer(nil)
                            }
                        }
                        if !allExcluded && (summary.assets > 0 || summary.debt > 0 || !summary.trend.isEmpty) {
                            AssetShortcut(title: "资产分析", symbol: "chart.pie.fill", id: "assets.analysis") {
                                panel = .analysis
                            }
                        }
                    }
                    .disabled(store.busy)
                } footer: {
                    if archived.count == store.accounts.count && !reviewingInclusion {
                        Text("所有账户都已归档，原来的计入设置仍生效。点下方账户可恢复使用。")
                    }
                }
                ForEach(store.accountKinds, id: \.self) { kind in
                    accountSection(AssetKind.appearance(kind).title, accounts: groups[kind] ?? [], summary: summary)
                }
                if !archived.isEmpty {
                    let allArchived = archived.count == store.accounts.count
                    if !allArchived && !reviewingInclusion {
                        Button {
                            // 只对这次展开、收起做列表增删过渡，刷新与隐私切换保持即时。
                            withAnimation(LedgerMotion.reveal.animation(reduceMotion: reduceMotion)) {
                                showingArchived.toggle()
                            }
                        } label: {
                            HStack {
                                let included = archived.filter(\.included).count
                                Label("已归档（\(archived.count)）", systemImage: "archivebox")
                                if included > 0 {
                                    Text("\(included) 个仍计入总额")
                                        .font(.caption)
                                        .foregroundStyle(LedgerStyle.secondary)
                                }
                                Spacer()
                                LedgerChevron(expanded: showingArchived)
                                    .font(.caption.bold())
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .ledgerPress()
                        .foregroundStyle(LedgerStyle.accent)
                        .accessibilityValue(showingArchived ? "已展开" : "已收起")
                        .accessibilityIdentifier("assets.archived")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    if allArchived || reviewingInclusion || showingArchived {
                        accountSection(allArchived || reviewingInclusion ? "已归档" : "", accounts: archived, summary: summary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .contentMargins(.top, 8, for: .scrollContent)
        .contentMargins(.horizontal, 18, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .refreshable { await store.refresh() }
        .modifier(AssetPresentation(panel: $panel, hidden: $hidden, onDismiss: restoreFocus))
        .onChange(of: allExcluded) { _, excluded in
            if !excluded { reviewingInclusion = false }
        }
        .reportErrors(store)
    }

    // 当全部排除时不把汇总的零误报为每个账户的余额，只有主动进入检查才改变列表操作。
    private var inclusionReview: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("暂无账户计入总额").font(.headline)
                Spacer()
                AssetVisibilityButton(hidden: $hidden).ledgerPress()
            }
            Text(reviewingInclusion ? "选择下方账户，打开「计入\(store.assetScope)总额」并保存。" : "各账户余额仍保留，\(store.assetScope)资产和负债暂不汇总。")
                .font(.subheadline).foregroundStyle(LedgerStyle.secondary).lineSpacing(3)
                .ledgerReplacement(reviewingInclusion)
            if store.allows(.write) {
                Button(reviewingInclusion ? "结束检查" : "检查计入设置") { reviewingInclusion.toggle() }
                    .font(.subheadline.weight(.semibold))
                    .ledgerReplacement(reviewingInclusion)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("assets.reviewInclusion")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .ledgerHero(.lilac, raised: false)
    }

    private func restoreFocus() {
        defer { presentedAccountID = nil }
        if let id = presentedAccountID, !store.accounts.contains(where: { $0.id == id }) {
            addFocused = true
        }
    }

    @ViewBuilder private func accountSection(_ title: String, accounts: [LedgerAccount], summary: AssetSummary) -> some View {
        if !accounts.isEmpty {
            Section {
                ForEach(accounts) { account in
                    if let balance = summary.balances[account.id] {
                        Button {
                            presentedAccountID = account.id
                            panel = reviewingInclusion ? .edit(account) : .detail(account.id)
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
                                Image(systemName: reviewingInclusion ? "slider.horizontal.3" : "chevron.right")
                                    .foregroundStyle(.secondary).font(.caption.bold())
                                    .ledgerSymbol(reviewingInclusion)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(LedgerStyle.ink)
                        .ledgerPress()
                        .disabled(store.busy)
                        .accessibilityHint(reviewingInclusion ? "检查此账户的计入设置" : "查看账户变动")
                        .accessibilityIdentifier((reviewingInclusion ? "assets.include." : "assets.account.") + account.id)
                    }
                }
                .listRowBackground(LedgerRowBackground())
                .listRowSeparator(.hidden)
            } header: {
                if !title.isEmpty { Text(title) }
            }
        }
    }

    private func accountName(_ account: LedgerAccount) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(account.name).font(.headline).ledgerReplacement(account.name)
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
            .ledgerNumber(hidden ? nil : balance)
    }
}

private struct AssetCard: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: AssetSummary
    @Binding var hidden: Bool
    let openAccount: (String) -> Void
    @State private var expanded = false
    @State private var negative: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label {
                    Text("所有账本共用").font(.subheadline.weight(.medium))
                } icon: {
                    Image(systemName: "person.2.fill")
                        .font(.caption)
                        .foregroundStyle(LedgerStyle.accent)
                        .frame(width: 30, height: 30)
                        .ledgerDisc(tone: LedgerTone.lilac.face)
                }
                Spacer()
                AssetVisibilityButton(hidden: $hidden)
                    .ledgerPress()
                    .ledgerDisc()
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(store.assetScope)净资产").font(.subheadline)
                    Text(hidden ? "••••••" : LedgerMoney.display(summary.net))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.45)
                        .ledgerNumber(hidden ? nil : summary.net)
                        .accessibilityIdentifier("assets.net")
                }
                .contentShape(Rectangle())
                .onTapGesture { if !hidden { expanded.toggle() } }
                Spacer(minLength: 0)
                if !hidden {
                    BalanceToggle(expanded: $expanded, title: "净资产构成", identifier: "assets.composition")
                }
            }
            if !hidden {
                BalanceBreakdown(expanded: expanded, asset: true, positive: summary.assets, negative: summary.debt) { debt in
                    negative = negative == debt ? nil : debt
                }
            }
            if !expanded || hidden {
                let layout = typeSize.ledgerRow()
                layout {
                    LedgerMetric(title: "总资产", amount: hidden ? nil : summary.assets, id: "assets.total", spacing: 4, opacity: 1)
                    LedgerMetric(title: "总负债", amount: hidden ? nil : summary.debt, id: "assets.debt", spacing: 4, opacity: 1)
                }
                .lineLimit(1).minimumScaleFactor(0.5)
            } else if let negative {
                AssetContributors(summary: summary, debt: negative, select: openAccount)
            }
        }
        .ledgerMotion(.liquid, value: expanded)
        .ledgerMotion(.reveal, value: negative)
        .transaction(value: hidden) { $0.disablesAnimations = true; $0.animation = nil }
        .onChange(of: hidden) { _, _ in expanded = false; negative = nil }
        .onChange(of: expanded) { _, open in if !open { negative = nil } }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero(.lilac, raised: false)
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
                .ledgerSymbol(hidden)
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
        List {
            if hidden {
                LedgerEmptyState(symbol: "eye.slash", title: "金额已隐藏", message: "轻点左上角的眼睛，查看\(store.assetScope)资产和负债。")
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
            } else {
                let summary = store.assetSummary
                composition(summary).listRowBackground(LedgerRowBackground()).listRowSeparator(.hidden)
                if !summary.trend.isEmpty {
                    trend(summary).listRowBackground(LedgerRowBackground()).listRowSeparator(.hidden)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .navigationTitle("资产分析")
        .toolbar { ToolbarItem(placement: .topBarLeading) { AssetVisibilityButton(hidden: $hidden) } }
        .safeAreaInset(edge: .top, spacing: 0) { SyncFailureNotice() }
        .refreshable { await store.refresh() }
    }

    private func composition(_ summary: AssetSummary) -> some View {
        let debtSelected = summary.assets == 0 || (showingDebt && summary.debt > 0)
        let parts = debtSelected ? summary.debtComposition : summary.composition
        let total = debtSelected ? summary.debt : summary.assets
        return Section {
            if summary.assets > 0 && summary.debt > 0 {
                LedgerSegments(title: "构成", choices: [false, true], selection: $showingDebt) {
                    $0 ? "负债构成" : "资产构成"
                }
                .accessibilityIdentifier("assets.composition")
            }
            if parts.isEmpty {
                Text("当前计入总额的账户余额均为零。")
                    .foregroundStyle(.secondary)
            } else {
                Chart(parts) { part in
                    SectorMark(angle: .value("金额", NSDecimalNumber(decimal: part.amount).doubleValue),
                               innerRadius: .ratio(0.72), angularInset: parts.count == 1 ? 0 : 1)
                        .foregroundStyle(AssetKind.appearance(part.id).color)
                }
                .frame(height: 168)
                .ledgerMotion(value: parts.map(\.id))
                .ledgerMotion(value: parts.map(\.amount))
                .accessibilityHidden(true)
                .overlay {
                    VStack(spacing: 3) {
                        Text(debtSelected ? "总负债" : "总资产").font(.caption).foregroundStyle(.secondary)
                            .ledgerReplacement(debtSelected)
                        Text(LedgerMoney.display(total))
                            .font(.subheadline.monospacedDigit().bold())
                            .foregroundStyle(LedgerStyle.ink)
                            .ledgerNumber(total)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: 104)
                    .accessibilityElement(children: .combine)
                }
                ForEach(parts) { part in
                    let style = AssetKind.appearance(part.id)
                    let share = part.amount / total
                    HStack {
                        Circle().fill(style.color).frame(width: 10, height: 10)
                        Text(style.title)
                        Text(share.formatted(.percent.precision(.fractionLength(0...1))))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .ledgerNumber(share)
                        Spacer()
                        Text(LedgerMoney.display(part.amount)).monospacedDigit()
                            .ledgerNumber(part.amount)
                            .accessibilityIdentifier("assets.slice." + part.id)
                    }
                    .lineLimit(1).minimumScaleFactor(0.55)
                }
            }
        } footer: {
            Text("仅统计计入总额的账户。正余额归入资产，负余额归入负债。")
        }
    }

    private func trend(_ summary: AssetSummary) -> some View {
        let points = metric.points(summary)
        return Section {
            LedgerSegments(title: "趋势指标", choices: AssetMetric.allCases, selection: $metric) { $0.rawValue }
                .accessibilityIdentifier("assets.trend")
            if !points.isEmpty {
                Chart(points) { point in
                    LineMark(x: .value("记账月", point.id),
                             y: .value("金额", NSDecimalNumber(decimal: point.amount).doubleValue))
                        .symbol(.circle)
                        .foregroundStyle(metric == .debt ? LedgerStyle.coral : LedgerStyle.accent)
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
                .ledgerMotion(value: metric)
                .ledgerMotion(value: points.map(\.amount))
                .accessibilityHidden(true)
                ForEach(points.reversed()) { point in
                    LabeledContent(point.id) {
                        Text(LedgerMoney.display(point.amount)).ledgerNumber(point.amount)
                    }
                    .monospacedDigit().minimumScaleFactor(0.55)
                    .accessibilityIdentifier("assets.point." + point.id)
                }
            }
        } header: {
            Text(metric.rawValue + "变化").ledgerReplacement(metric)
        } footer: {
            Text("按当前计入设置回算月末余额，显示最近六个有记录的月份。")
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

// 列表和详情共用同一关闭时机。回执的撤销倒计时从编辑器完全退出后开始。
struct AssetPresentation: ViewModifier {
    @Binding var panel: AssetPanel?
    @Binding var hidden: Bool
    var onDismiss: () -> Void = {}
    @State private var pending: LedgerMovement?
    @State private var receipt: LedgerMovement?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                AssetReceipt(movement: $receipt, hidden: hidden)
            }
            .sheet(item: $panel, onDismiss: {
                if let pending {
                    receipt = pending
                    self.pending = nil
                }
                onDismiss()
            }) { panel in
                AssetSheet(panel: panel, hidden: $hidden, savedMovement: $pending).ledgerSheet()
            }
    }
}

private struct AssetSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let panel: AssetPanel
    @Binding var hidden: Bool
    @Binding var savedMovement: LedgerMovement?

    var body: some View {
        NavigationStack {
            Group {
                switch panel {
                case .detail(let id):
                    AssetDetail(id: id, hidden: $hidden)
                        .toolbar { done }
                case .edit(let account):
                    if let account, !store.accounts.contains(where: { $0.id == account.id }) {
                        RemovedAsset()
                    } else {
                        AssetAccountEditor(account: account, hidden: hidden)
                    }
                case .transfer(let preferred):
                    AssetMovementEditor(accounts: store.accounts, preferred: preferred, hidden: hidden,
                                        savedMovement: $savedMovement)
                case .adjustment(let account, let balance):
                    AssetMovementEditor(accounts: store.accounts, preferred: account, balance: balance, hidden: hidden,
                                        savedMovement: $savedMovement)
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
