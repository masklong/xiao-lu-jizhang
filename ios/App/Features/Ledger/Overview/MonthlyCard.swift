import SwiftUI

struct MonthlyCard: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    let summary: LedgerSummary
    let compact: Bool
    @Binding var report: ReportDetail?
    let manageBooks: () -> Void
    @State private var choosing = false
    @State private var showingBalance = false
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var enlarged: AmountDetail?

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 8) {
            HStack(spacing: 0) {
                Button {
                    choosing = true
                } label: {
                    HStack(spacing: 6) {
                        Text(LedgerDate.monthTitle(month)).font(.headline).lineLimit(1).minimumScaleFactor(0.65)
                            .ledgerReplacement(summary.monthKey)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint("选择月份")
                .accessibilityIdentifier("book.month")
                Spacer(minLength: 2)
                if !typeSize.isAccessibilitySize, summary.monthKey != LedgerDate.monthKey(Date()) {
                    Button("本月") { month = Date() }
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("回到本月")
                        .accessibilityIdentifier("book.today")
                }
                monthButton(-1)
                monthButton(1)
            }
            .ledgerPress()
            .ledgerMotion(.feedback, value: summary.monthKey == LedgerDate.monthKey(Date()))
            .padding(.trailing, -10)
            if !compact {
                // 宽度不足时先让插画退出，完整显示大额数字与辅助字号。
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 4) {
                            amounts(illustrated: true).fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            if let book = store.currentBook {
                                MonthlyCover(book: book, manage: manageBooks).entryAnchor(.book)
                            }
                        }
                    }
                    amounts(illustrated: false)
                }
                .padding(.bottom, 5)
                .transition(.opacity)
                if !hidden {
                    BalanceBreakdown(expanded: showingBalance, asset: false,
                                     positive: summary.income, negative: summary.spent) { expense in
                        if let period = ReportPeriod(.month, containing: month) {
                            report = ReportDetail(period: period, category: nil, expense: expense, bookID: store.currentBook?.id)
                        }
                    }
                }
            }
        }
        .foregroundStyle(LedgerStyle.ink)
        .padding(.horizontal, 20)
        .padding(.top, compact ? 1 : 8)
        .padding(.bottom, compact ? 1 : 10)
        .background {
            let tone = CoverDesign.tone(for: store.currentBook?.icon ?? "")
            LedgerPaper(tone: compact ? nil : tone, radius: compact ? 20 : 30, strength: 0.78, raised: false)
        }
        .ledgerMotion(.liquid, value: showingBalance)
        .transaction(value: hidden) { $0.disablesAnimations = true; $0.animation = nil }
        .onChange(of: hidden) { _, _ in showingBalance = false }
        .onChange(of: store.currentBook?.id) { _, _ in
            enlarged = nil
            showingBalance = false
        }
        .onChange(of: summary.monthKey) { _, _ in enlarged = nil }
        .sheet(item: $enlarged) { amount in
            if !hidden, let book = store.currentBook {
                ScrollView {
                    VStack(spacing: 20) {
                        Text(book.name).font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                        Text(LedgerDate.monthTitle(month) + " · " + amount.id).font(.headline)
                        let value = LedgerMoney.display(store.monthlySummary(month)[keyPath: amount.field])
                        ViewThatFits(in: .horizontal) {
                            Text(value).fixedSize()
                            ScrollView(.horizontal) { Text(value).fixedSize() }
                        }
                        .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                        .textSelection(.enabled)
                        Button("完成") { enlarged = nil }.ledgerPrimaryButton()
                    }
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .ledgerHero(.blue)
                    .padding(18)
                }
                .scrollBounceBehavior(.basedOnSize)
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .ledgerSheet()
            }
        }
        .sheet(isPresented: $choosing) {
            MonthPicker(month: $month)
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(410), .large])
                .ledgerSheet()
        }
    }

    private func amounts(illustrated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("本月支出").font(.subheadline.weight(.medium))
            amount("本月支出", field: \.spent, id: "book.spent", illustrated: illustrated)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 22) { metrics }.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 10) { metrics }
                    .minimumScaleFactor(0.65)
            }
            .padding(.top, 12)
        }
        .lineLimit(1)
        .monospacedDigit()
    }

    @ViewBuilder private var metrics: some View {
        metric("收入", \.income, "book.income")
        metric("结余", \.balance, "book.balance")
            .contentShape(Rectangle())
            .onTapGesture { if !hidden { showingBalance.toggle() } }
            .overlay(alignment: .leading) {
                if !hidden {
                    // 复用标题和数值的高度，避免挤掉右侧账本封面和长金额放大键。
                    Button { showingBalance.toggle() } label: {
                        Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .ledgerPress().accessibilityIdentifier("book.composition")
                    .accessibilityLabel(showingBalance ? "收起结余构成" : "展开结余构成")
                }
            }
    }

    private func metric(_ title: String, _ field: KeyPath<LedgerSummary, Decimal>, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(title).font(.caption.weight(.medium))
                if id == "book.balance" && !hidden {
                    LedgerChevron(expanded: showingBalance).font(.caption2.bold())
                }
            }
            amount(title, field: field, id: id, illustrated: false)
                .font(.system(.headline, design: .rounded, weight: .semibold))
        }
    }

    // 普通金额保留一行文本。空间不足先撤下插画，仍放不下才出现放大操作。
    private struct AmountDetail: Identifiable {
        let id: String
        let field: KeyPath<LedgerSummary, Decimal>
    }

    @ViewBuilder private func amount(_ title: String, field: KeyPath<LedgerSummary, Decimal>, id: String, illustrated: Bool) -> some View {
        if hidden {
            Text("••••").accessibilityLabel("金额已隐藏").accessibilityIdentifier(id)
        } else {
            let value = LedgerMoney.display(summary[keyPath: field])
            let label = Text(value).ledgerNumber(summary[keyPath: field]).accessibilityIdentifier(id)
            if illustrated {
                label.fixedSize()
            } else {
                ViewThatFits(in: .horizontal) {
                    label.fixedSize()
                    HStack(spacing: 2) {
                        label.minimumScaleFactor(0.5)
                        Button {
                            enlarged = AmountDetail(id: title, field: field)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                                .font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .ledgerPress()
                        .accessibilityLabel("查看完整" + title)
                        .accessibilityIdentifier(id + ".expand")
                    }
                    .onTapGesture { enlarged = AmountDetail(id: title, field: field) }
                }
            }
        }
    }

    private func monthButton(_ step: Int) -> some View {
        let next = LedgerDate.shift(month, months: step)
        return Button {
            if let next { month = next }
        } label: {
            Label(step < 0 ? "上个月" : "下个月", systemImage: step < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly)
                .font(.subheadline.bold())
                .frame(width: 33, height: 33)
                .ledgerDisc()
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(next == nil)
        .accessibilityIdentifier(step < 0 ? "book.previousMonth" : "book.nextMonth")
    }
}

// 选月前只在弹层内翻年，取消不会改变首页月份。
struct MonthPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    @State private var year: Int

    init(month: Binding<Date>) {
        _month = month
        _year = State(initialValue: Calendar(identifier: .gregorian).component(.year, from: month.wrappedValue))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        yearButton(-1)
                        Spacer()
                        Text(String(year) + " 年").font(.title3.bold()).monospacedDigit()
                            .ledgerNumber(Decimal(year))
                        Spacer()
                        yearButton(1)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 8) {
                        ForEach(1...12, id: \.self) { number in
                            let key = String(format: "%04d-%02d", year, number)
                            let selected = LedgerDate.monthKey(month) == key
                            Button {
                                guard let date = LedgerDate.date(key + "-01") else { return }
                                select(date)
                            } label: {
                                Text("\(number) 月").font(.body.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .ledgerChoice(selected)
                                    .ledgerMotion(.selection, value: selected)
                            }
                            .ledgerPress()
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("month." + key)
                        }
                    }
                    Button("回到本月") { select(Date()) }
                        .frame(maxWidth: .infinity)
                        .ledgerPrimaryButton()
                        .accessibilityIdentifier("month.today")
                }
                .padding(.horizontal, 20)
            }
            .ledgerScene()
            .navigationTitle("选择月份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }

    private func yearButton(_ step: Int) -> some View {
        Button {
            year += step
        } label: {
            Label(step < 0 ? "上一年" : "下一年", systemImage: step < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly).frame(width: 33, height: 33)
                .ledgerDisc()
                .frame(width: 44, height: 44)
        }
        .disabled(!(1...9999).contains(year + step))
    }

    private func select(_ date: Date) {
        month = date
        dismiss()
    }
}

// 仅封面区域允许横向分页，明细列表的滚动、侧滑和月份按钮保持独立。
private struct MonthlyCover: View {
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let book: LedgerBook
    let manage: () -> Void

    var body: some View {
        let available = store.books.filter { !$0.archived }
        Group {
            if available.count > 1 {
                TabView(selection: Binding(get: { book.id }, set: select)) {
                    ForEach(available) { item in
                        cover(item).tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .overlay(alignment: .bottom) {
                    if available.count <= 6 {
                        HStack(spacing: 4) {
                            ForEach(available) { item in
                                Capsule().fill(LedgerStyle.ink.opacity(item.id == book.id ? 0.82 : 0.22))
                                    .frame(width: item.id == book.id ? 10 : 4, height: 4)
                            }
                        }
                        .ledgerMotion(.selection, value: book.id)
                        .accessibilityHidden(true)
                    }
                }
            } else {
                cover(book)
            }
        }
        .frame(width: 118, height: 132)
        .disabled(store.busy)
    }

    private func cover(_ item: LedgerBook) -> some View {
        Button(action: manage) {
            BookCover(symbol: item.icon)
                .frame(width: 90)
                .rotationEffect(.degrees(reduceMotion ? 0 : 5))
                .frame(width: 116, height: 122)
                .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityLabel("管理账本，" + item.name)
        .accessibilityIdentifier("book.cover." + item.id)
    }

    private func select(_ id: String) {
        guard !store.busy, id != store.currentBook?.id,
              store.books.contains(where: { $0.id == id && !$0.archived }) else { return }
        store.selectBook(id)
    }
}
