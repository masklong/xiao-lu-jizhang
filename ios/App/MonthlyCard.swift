import SwiftUI

struct MonthlyCard: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var month: Date
    let summary: LedgerSummary
    let compact: Bool
    let saved: UUID?
    @State private var choosing = false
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
            .buttonStyle(.plain)
            .padding(.trailing, -10)
            if !compact {
                // 宽度不足时先让插画退出，完整显示大额数字与辅助字号。
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 4) {
                            amounts(illustrated: true).fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            Image("ReadingDeer")
                                .resizable().scaledToFit()
                                .frame(width: 118, height: 118)
                                .rotationEffect(.degrees(reduceMotion || saved == nil ? 0 : -6), anchor: .bottom)
                                .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.36), value: saved)
                                .accessibilityHidden(true)
                        }
                    }
                    amounts(illustrated: false)
                }
                .padding(.bottom, 13)
            }
        }
        .foregroundStyle(compact ? LedgerStyle.ink : LedgerStyle.forest)
        .padding(.horizontal, 20)
        .padding(.top, compact ? 1 : 8)
        .padding(.bottom, compact ? 1 : 10)
        .background(compact ? LedgerStyle.surface : LedgerStyle.honey,
                    in: RoundedRectangle(cornerRadius: compact ? 16 : 25, style: .continuous))
        .onChange(of: store.currentBook?.id) { _, _ in enlarged = nil }
        .onChange(of: summary.monthKey) { _, _ in enlarged = nil }
        .sheet(item: $enlarged) { amount in
            if !hidden, let book = store.currentBook {
                VStack(spacing: 20) {
                    Text(book.name).font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                    Text(LedgerDate.monthTitle(month) + " · " + amount.id).font(.headline)
                    Text(LedgerMoney.display(store.monthlySummary(month)[keyPath: amount.field]))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .textSelection(.enabled)
                    Button("完成") { enlarged = nil }.frame(minHeight: 44)
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $choosing) {
            MonthPicker(month: $month)
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(410), .large])
                .presentationDragIndicator(.visible)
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
        .contentTransition(reduceMotion || hidden ? .identity : .numericText())
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: summary.spent)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: summary.income)
    }

    @ViewBuilder private var metrics: some View {
        metric("收入", \.income, "book.income")
        metric("结余", \.balance, "book.balance")
    }

    private func metric(_ title: String, _ field: KeyPath<LedgerSummary, Decimal>, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.medium))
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
            let label = Text(value).accessibilityIdentifier(id)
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
                        .buttonStyle(.plain)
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
                                    .foregroundStyle(selected ? LedgerStyle.onAccent : LedgerStyle.ink)
                                    .background(selected ? LedgerStyle.accent : LedgerStyle.surface,
                                                in: RoundedRectangle(cornerRadius: 14))
                            }
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("month." + key)
                        }
                    }
                    Button("回到本月") { select(Date()) }
                        .font(.headline).frame(minHeight: 44)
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
                .labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
        .disabled(!(1...9999).contains(year + step))
    }

    private func select(_ date: Date) {
        month = date
        dismiss()
    }
}
