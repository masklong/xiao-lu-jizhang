import SwiftUI

struct MonthlyCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var month: Date
    let summary: LedgerSummary
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Text(LedgerDate.monthTitle(month))
                    .font(.headline.monospacedDigit())
                    .accessibilityIdentifier("book.month")
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    monthButton(-1)
                    Divider().frame(height: 15)
                    monthButton(1)
                }
                .ledgerGlass(in: Capsule(), interactive: false)
            }
            // 搜索键盘出现时仍能切月，把屏幕空间留给搜索结果。
            if !compact {
                // 金额优先保留原始字号，宽度不足时移除图形，再给长金额缩放空间。
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 8) {
                            spending.fixedSize()
                            Spacer(minLength: 0)
                            FamilyEmblem().frame(width: 83, height: 70).accessibilityHidden(true)
                        }
                    }
                    spending
                        .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider().overlay(LedgerStyle.ink.opacity(0.08))
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    metric("收入", amount: summary.income, id: "book.income")
                    metric("结余", amount: summary.balance, id: "book.balance")
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.48)
        .padding(.horizontal, 20)
        .padding(.top, compact ? 6 : 13)
        .padding(.bottom, compact ? 6 : 20)
        .foregroundStyle(LedgerStyle.ink)
        .ledgerHero()
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: summary.spent)
    }

    private var spending: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("本月支出")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(LedgerStyle.ink.opacity(0.75))
            Text(LedgerMoney.display(summary.spent))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityIdentifier("book.spent")
        }
    }

    private func monthButton(_ step: Int) -> some View {
        let next = LedgerDate.shift(month, months: step)
        return Button {
            if let next { month = next }
        } label: {
            Label(step < 0 ? "上个月" : "下个月", systemImage: step < 0 ? "chevron.left" : "chevron.right")
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(next == nil)
        .accessibilityIdentifier(step < 0 ? "book.previousMonth" : "book.nextMonth")
    }

    private func metric(_ title: String, amount: Decimal, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(LedgerStyle.ink.opacity(0.75))
            Text(LedgerMoney.display(amount))
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// 家庭标记属于内容插图，不让它和可交互的月份按钮一起合并。
private struct FamilyEmblem: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [.white.opacity(0.80), LedgerStyle.honey, .orange],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 1))
                .frame(width: 33, height: 33)
                .offset(x: 20, y: -14)
            Image(systemName: "house.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(LinearGradient(colors: [scheme == .dark ? .white : Color(red: 0.12, green: 0.84, blue: 0.77),
                                                         scheme == .dark ? LedgerStyle.accent : LedgerStyle.action,
                                                         Color(red: 0.02, green: 0.38, blue: 0.59)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: LedgerStyle.action.opacity(0.26), radius: 6, y: 6)
                .frame(width: 59, height: 55)
                .offset(x: -5, y: 5)
            Image(systemName: "sparkle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .offset(x: -25, y: -19)
        }
    }
}
