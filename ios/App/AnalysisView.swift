import SwiftUI

struct AnalysisView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    let add: (Bool, Date) -> Void
    @State private var unit = ReportPeriod.Unit.month
    @State private var preferredExpense: Bool?
    @State private var mode = AnalysisChartMode.Mode.line
    @State private var detail: ReportDetail?
    @Namespace private var direction

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                let period = ReportPeriod(unit, containing: month)
                PeriodControls(date: $month, unit: $unit, period: period, budget: false)
                if let period {
                    let expense = preferredExpense ?? period.prefersExpenses(in: store.entries)
                    breakdown(AnalysisReport(entries: store.entries, period: period, expense: expense), expense: expense)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
        .refreshable { await store.refresh() }
        .sheet(item: $detail) { ReportEntries(detail: $0) }
        .onChange(of: store.currentBook?.id, initial: true) { _, _ in
            // 仅首次进入、切账本时自动选方向。逐期比较或后台同步时不改掉正在看的方向。
            preferredExpense = ReportPeriod(unit, containing: month)?.prefersExpenses(in: store.entries)
        }
    }

    @ViewBuilder private func breakdown(_ report: AnalysisReport, expense: Bool) -> some View {
        VStack(spacing: 14) {
            let controls = typeSize >= .xxLarge ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            controls {
                HStack(spacing: 4) {
                    kindButton(true, selected: expense)
                    kindButton(false, selected: !expense)
                }
                .ledgerMotion(.selection, value: expense)
                if typeSize < .xxLarge { Spacer(minLength: 0) }
                if !report.entries.isEmpty {
                    AnalysisChartMode(mode: $mode)
                }
            }
            let layout = typeSize.ledgerRow(alignment: .top, spacing: 12)
            layout {
                LedgerMetric(title: expense ? "总支出" : "总收入", amount: report.total, id: "analysis.total",
                             font: .system(.title, design: .rounded, weight: .bold))
                if !report.entries.isEmpty, unit != .day {
                    DailyMetric(amount: report.average, period: report.period)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.45)
            if !report.entries.isEmpty {
                // 切换周期、类型或账本后清空选点，保留用户选择的图表样式。
                let open: (TrendPoint?) -> Void = { point in
                    detail = ReportDetail.forTrend(point, in: report, expense: expense)
                }
                let identity = "\(store.currentBook?.id ?? "")-\(report.period.key)-\(unit.rawValue)-\(expense)"
                // 清单可能包含大量逐笔记录，切换时只淡换容器，避免逐行参与布局动画。
                ZStack(alignment: .top) {
                    if mode == .list {
                        VStack(spacing: 14) {
                            Button("本期明细") { open(nil) }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(LedgerStyle.accent)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("analysis.allEntries")
                            AnalysisTrendList(points: report.trend, unit: unit, expense: expense, inspect: open)
                        }
                        .transition(.opacity)
                    } else {
                        AnalysisTrend(points: report.trend, unit: unit, bars: mode == .bar, inspect: open)
                            .id(identity)
                            .transition(.opacity)
                    }
                }
                .clipped()
                .ledgerMotion(.feedback, value: mode == .list ? nil : identity)
            }
        }
        .padding(18)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero()
        .ledgerMotion(.change, value: report.entries.isEmpty)
        if report.entries.isEmpty {
            emptyReport(report.period, expense: expense)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(expense ? "支出分类" : "收入分类").font(.headline).ledgerReplacement(expense)
                if report.categories.count > 1 {
                    CategoryDistribution(categories: report.categories)
                }
                ForEach(report.categories) { category in
                    ranking(category, period: report.period, expense: expense, showShare: report.categories.count > 1)
                }
                .ledgerMotion(value: report.categories.map(\.id))
            }
            .padding(16)
            .ledgerPanel()
        }
    }

    // 仅在另一方向有数据时提供原周期切换，保留原来的补记或切期入口。
    private func emptyReport(_ period: ReportPeriod, expense: Bool) -> some View {
        let latest = store.entries.first { $0.expense == expense }.flatMap { LedgerDate.date($0.date) }
        let kind = expense ? "支出" : "收入"
        let opposite = expense ? "收入" : "支出"
        let hasOpposite = store.entries.contains { $0.expense != expense && period.contains($0.date) }
        return VStack(spacing: 8) {
            LedgerEmptyState(symbol: "chart.xyaxis.line", title: "本期还没有\(kind)",
                             message: latest == nil ? "记下第一笔\(kind)后，就能看到趋势和分类。" : "可以补记一笔，或查看最近有\(kind)的日期。")
            if hasOpposite {
                Button("查看本期\(opposite)") { preferredExpense = !expense }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    .accessibilityIdentifier("analysis.opposite")
            }
            let addEntry = Button("记一笔\(kind)") { add(expense, period.draftDate(selection: month)) }
                .disabled(store.busy)
                .accessibilityIdentifier("analysis.add")
            if let latest, let recent = ReportPeriod(unit, containing: latest) {
                Button("查看" + recent.displayTitle + "的" + kind) {
                    preferredExpense = expense
                    month = latest
                }
                .ledgerPrimaryButton()
                .accessibilityIdentifier("analysis.latest")
                addEntry.font(.headline).frame(minHeight: 44).foregroundStyle(LedgerStyle.accent)
            } else {
                addEntry.ledgerPrimaryButton()
            }
        }
    }

    private func kindButton(_ spending: Bool, selected: Bool) -> some View {
        Button {
            preferredExpense = spending
        } label: {
            Text(spending ? "支出" : "收入")
                .font(.subheadline.weight(selected ? .bold : .medium))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .ledgerPress()
        .ledgerSelection(selected, in: direction)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(spending ? "analysis.expense" : "analysis.income")
    }

    private func ranking(_ category: CategoryTotal, period: ReportPeriod, expense: Bool, showShare: Bool) -> some View {
        VStack {
            Button {
                detail = ReportDetail(period: period, category: category.id, expense: expense, bookID: store.currentBook?.id)
            } label: {
                HStack(spacing: 10) {
                    CategoryIcon(category: category.id)
                    VStack(alignment: .leading, spacing: 8) {
                        let layout = typeSize.ledgerRow(spacing: 6)
                        layout {
                            Text(category.id).font(.headline)
                            if showShare {
                                Text(category.shareText)
                                    .ledgerNumber(category.share)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                            Text(LedgerMoney.display(category.amount))
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .ledgerNumber(category.amount)
                        }
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        if showShare {
                            ProgressView(value: NSDecimalNumber(decimal: category.share).doubleValue)
                                .tint(LedgerCategory.appearance(category.id).color)
                                .ledgerMotion(value: category.share)
                                .accessibilityHidden(true)
                        }
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .ledgerPress()
            .accessibilityIdentifier("analysis.category.\(category.id)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stats.\(expense ? "expense" : "income").\(category.id)")
    }
}

// 图表和预算沿用首页的日期交互，点标题选择日期，离开当前周期才出现返回按钮。
struct PeriodControls: View {
    @Binding var date: Date
    @Binding var unit: ReportPeriod.Unit
    let period: ReportPeriod?
    let budget: Bool
    @Namespace private var selection
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosing = false

    private var prefix: String { budget ? "budget" : "analysis" }

    var body: some View {
        VStack(spacing: 6) {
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
                    .ledgerPress()
                    .ledgerSelection(value == unit, in: selection)
                    .accessibilityAddTraits(value == unit ? .isSelected : [])
                    .accessibilityIdentifier("\(prefix).\(value.rawValue)")
                }
            }
            .ledgerMotion(.selection, value: unit)
            .padding(3)
            .background(LedgerStyle.ink.opacity(0.06), in: Capsule())
            HStack(spacing: 2) {
                arrow(-1)
                if let period {
                    let layout = typeSize.isAccessibilitySize || unit == .week
                        ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
                    let title = period.displayTitle
                    let showReturn = !(period.start..<period.end).contains(Date())
                    layout {
                        Button { choosing = true } label: {
                            HStack(spacing: 6) {
                                Text(title)
                                    .font(.headline.monospacedDigit())
                                    .ledgerReplacement(title)
                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                    .minimumScaleFactor(0.75)
                                Image(systemName: "chevron.down").font(.caption2.bold())
                            }
                            .foregroundStyle(LedgerStyle.ink)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityHint("选择日期")
                        .accessibilityIdentifier("\(prefix).current")
                        if showReturn {
                            Button(unit.currentTitle) { date = Date() }
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityLabel("回到" + unit.currentTitle)
                                .accessibilityIdentifier("\(prefix).today")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .ledgerMotion(.selection, value: showReturn)
                } else {
                    Button("回到" + unit.currentTitle) { date = Date() }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                arrow(1)
            }
            .sheet(isPresented: $choosing) {
                if unit == .month {
                    MonthPicker(month: $date)
                        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(410), .large])
                        .presentationDragIndicator(.visible)
                } else {
                    ReportDatePicker(date: $date, unit: unit)
                        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(500), .large])
                        .presentationDragIndicator(.visible)
                }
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

// 选年保留原来的月日，闰日由公历自动调整。选周时点该周内任意一天即可。
private struct ReportDatePicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var date: Date
    let unit: ReportPeriod.Unit

    var body: some View {
        NavigationStack {
            Group {
                if unit == .year {
                    years
                } else {
                    ScrollView {
                        DatePicker("选择日期", selection: Binding(get: { date }, set: select), displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .environment(\.calendar, ReportPeriod.calendar)
                            .padding(.horizontal)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("回到" + unit.currentTitle) { select(Date()) }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(LedgerStyle.paper)
            }
            .ledgerScene()
            .navigationTitle(unit == .year ? "选择年份" : "选择日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }

    private var years: some View {
        let selected = ReportPeriod.calendar.component(.year, from: date)
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(1...9999, id: \.self) { year in
                        Button {
                            if let shifted = ReportPeriod(.year, containing: date)?.shifted(year - selected, from: date) {
                                select(shifted)
                            }
                        } label: {
                            Text(String(year)).font(.body.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .foregroundStyle(selected == year ? LedgerStyle.onAccent : LedgerStyle.ink)
                                .background(selected == year ? LedgerStyle.accent : LedgerStyle.surface,
                                            in: RoundedRectangle(cornerRadius: 14))
                        }
                        .ledgerPress()
                        .accessibilityAddTraits(selected == year ? .isSelected : [])
                        .accessibilityIdentifier("year.\(year)")
                    }
                }
                .padding(.horizontal, 20)
            }
            .onAppear { proxy.scrollTo(selected, anchor: .center) }
        }
    }

    private func select(_ value: Date) {
        guard ReportPeriod(unit, containing: value) != nil else { return }
        date = value
        dismiss()
    }
}

private extension ReportPeriod {
    var displayTitle: String {
        let locale = Locale(identifier: "zh_CN")
        let calendar = Calendar(identifier: .gregorian)
        switch unit {
        case .day:
            return start.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar))
        case .week:
            guard let last = LedgerDate.date(lastKey) else { return title }
            return (start..<last).formatted(Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar))
        case .month, .year: return title
        }
    }
}

struct ReportDetail: Identifiable {
    let id = UUID()
    let period: ReportPeriod
    let category: String?
    let expense: Bool
    var entryID: String?
    var bookID: String?

    // 年图按月、周月图按天回查；日图按新增顺序展示，明细数组则是倒序。
    static func forTrend(_ point: TrendPoint?, in report: AnalysisReport, expense: Bool) -> ReportDetail? {
        let period = report.period
        let bookID = report.entries.first?.bookId
        guard let point else { return ReportDetail(period: period, category: nil, expense: expense, bookID: bookID) }
        guard point.amount > 0 else { return nil }
        if period.unit == .day {
            guard let id = point.entryID, report.entries.contains(where: { $0.id == id }) else { return nil }
            return ReportDetail(period: period, category: nil, expense: expense, entryID: id, bookID: bookID)
        }
        let unit: ReportPeriod.Unit = period.unit == .year ? .month : .day
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(byAdding: unit.component, value: point.id, to: period.start),
              let slice = ReportPeriod(unit, containing: date), period.contains(slice.firstKey) else { return nil }
        return ReportDetail(period: slice, category: nil, expense: expense, bookID: bookID)
    }

    func records(in entries: [Entry]) -> [Entry] {
        let rows = period.filter(entries, expense: expense, category: category)
        return rows.filter { (entryID == nil || $0.id == entryID) && (bookID == nil || $0.bookId == bookID) }
    }
}

struct ReportEntries: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var hadRows = false
    @State private var draft: EntryDraft?
    @State private var saved: Entry?
    @State private var receipt: LedgerReceipt?
    let detail: ReportDetail

    var body: some View {
        let entries = detail.records(in: store.entries)
        let accounts = Dictionary(uniqueKeysWithValues: store.accounts.map { ($0.id, $0.displayName) })
        NavigationStack {
            List {
                if entries.isEmpty {
                    if hadRows || detail.entryID != nil {
                        RemovedDetail(identifier: "report.return")
                            .listRowBackground(Color.clear)
                    } else {
                        LedgerEmptyState(symbol: "list.bullet", title: "没有匹配的记录", message: "换个分类或周期再看看。")
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, item in
                            VStack(alignment: .leading, spacing: 4) {
                                if detail.period.unit != .day, index == 0 || entries[index - 1].date != item.date {
                                    Text(LedgerDate.dayTitle(item.date))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(LedgerStyle.secondary)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                EntryRow(entry: item, account: item.accountId.flatMap { accounts[$0] }, hidden: hidden) {
                                    edit(item)
                                }
                                .disabled(store.busy)
                            }
                        }
                        .listRowSeparator(.hidden)
                    } header: {
                        VStack(alignment: .leading, spacing: 6) {
                            if let book = store.currentBook, store.books.count > 1 {
                                Label(book.name, systemImage: book.icon).font(.subheadline)
                            }
                            Text("\(detail.period.displayTitle) · \(entries.count) 笔").font(.subheadline)
                                .ledgerNumber(Decimal(entries.count))
                            let total = hidden ? nil : entries.reduce(Decimal.zero) { $0 + Decimal($1.amount) }
                            amountText(total)
                                .ledgerNumber(total)
                                .font(.system(.title, design: .rounded, weight: .bold))
                                .foregroundStyle(LedgerStyle.ink)
                                .lineLimit(1).minimumScaleFactor(0.5)
                                .accessibilityIdentifier("report.total")
                        }
                        .textCase(nil)
                        .accessibilityElement(children: .contain)
                        .padding(.bottom, 8)
                    }
                    .listRowBackground(LedgerRowBackground())
                }
            }
            .onChange(of: entries.isEmpty, initial: true) { _, empty in
                if !empty { hadRows = true }
            }
            .onChange(of: store.currentBook?.id, initial: true) { _, bookID in
                if bookID != detail.bookID, draft == nil { dismiss() }
            }
            .safeAreaInset(edge: .top, spacing: 0) { SyncFailureNotice() }
            .refreshable { await store.refresh() }
            .scrollContentBackground(.hidden)
            .ledgerScene()
            .navigationTitle((detail.category ?? "") + (detail.expense ? "支出明细" : "收入明细"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("完成") { dismiss() }.accessibilityIdentifier("report.done")
            }
        }
        .sheet(item: $draft, onDismiss: finishEditing) { draft in
            EntryEditor(draft: draft, onRemoved: {}) { _, item in saved = item }
                .reportErrors(store)
                .presentationCornerRadius(28)
        }
        .overlay(alignment: .bottom) {
            LedgerConfirmation(receipt: $receipt, identifier: "report.saved")
        }
        .reportErrors(store)
    }

    private func amountText(_ amount: Decimal?) -> some View {
        let text = amount.map(LedgerMoney.display)
        return Text(text ?? "••••••").accessibilityLabel(text ?? "金额已隐藏")
    }

    private func edit(_ item: Entry) {
        guard let date = LedgerDate.date(item.date), let bookID = item.bookId, bookID == store.currentBook?.id else {
            store.error = "无法读取这笔记录的记账日或账本，请刷新后重试"
            return
        }
        receipt = nil
        draft = EntryDraft(entry: item, date: date, bookId: bookID)
    }

    // 编辑过程中账本可能被家人归档。等编辑器自行收起，再退出失效的查询，保留手上的草稿。
    private func finishEditing() {
        defer { saved = nil }
        if let saved, detail.records(in: [saved]).isEmpty {
            if saved.bookId != detail.bookID, let book = store.books.first(where: { $0.id == saved.bookId }) {
                store.bookNotice = "记录已移到「" + book.name + "」"
            } else {
                store.bookNotice = "记录已更新，已移出原来的明细范围"
            }
            dismiss()
        } else if store.currentBook?.id != detail.bookID {
            dismiss()
        } else if saved != nil {
            receipt = LedgerReceipt(message: "已更新记录")
        }
    }
}

// 总金额和可用余额有不同的时间口径，只在主动查看时解释。
struct DailyMetric: View {
    let amount: Decimal
    let period: ReportPeriod
    var remainingDays: Int?
    @State private var explaining = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var explanation: String {
        if let remainingDays {
            let scope = remainingDays < period.days || period.contains(LedgerDate.key(Date())) ? "含今天" : "按整期"
            return "剩余预算 ÷ \(remainingDays) 天（\(scope)），向下取整到分。超支时按零算。"
        }
        return "本期合计 ÷ \(period.days) 天。按完整周期计算，没记账的日子也算在内。"
    }

    var body: some View {
        let budget = remainingDays != nil
        let id = budget ? "budget.daily" : "analysis.average"
        let title = budget ? "还剩" : "日均 ·"
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(LedgerMotion.reveal.animation(reduceMotion: reduceMotion)) { explaining.toggle() }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        let days = remainingDays ?? period.days
                        Text("\(title) \(days) 天").ledgerNumber(Decimal(days))
                        Image(systemName: explaining ? "chevron.up.circle" : "info.circle")
                            .ledgerSymbol(explaining)
                            .accessibilityHidden(true)
                    }
                    .font(budget ? .footnote : .subheadline)
                    .foregroundStyle(LedgerStyle.secondary)
                    Text((budget ? "日均可用 " : "") + LedgerMoney.display(amount))
                        .font(budget ? .subheadline.weight(.medium) : .system(.title2, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .ledgerNumber(amount)
                        .accessibilityIdentifier(id)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .ledgerPress()
            .accessibilityHint(explaining ? "收起计算方式" : "查看日均计算方式")
            .accessibilityIdentifier(id + ".info")
            if explaining {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(LedgerStyle.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.ledgerReveal)
                    .accessibilityIdentifier(id + ".explanation")
            }
        }
        .onChange(of: period.key) { _, _ in explaining = false }
    }
}

struct RemovedDetail: View {
    @Environment(\.dismiss) private var dismiss
    let identifier: String

    var body: some View {
        VStack(spacing: 16) {
            LedgerEmptyState(symbol: "tray", title: "已移除", message: "这项内容已不在当前列表中。")
            Button("返回列表") { dismiss() }
                .ledgerPrimaryButton()
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ledgerScene()
    }
}
