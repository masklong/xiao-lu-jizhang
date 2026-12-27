import SwiftUI

struct MonthlyCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    let summary: LedgerSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                Text(LedgerDate.monthTitle(month))
                    .font(.headline.monospacedDigit())
                    .accessibilityIdentifier("book.month")
                Spacer()
                monthButton(-1)
                monthButton(1)
            }
            // 普通金额按原字号排版，空间不足先隐藏插画，金额独占整行后才允许缩小。
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 8) {
                        spending.fixedSize()
                        Spacer(minLength: 0)
                        Hillside()
                            .frame(width: 126, height: 78)
                            .accessibilityHidden(true)
                    }
                }
                spending
                    .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().overlay(.white.opacity(0.24))
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                metric("收入", amount: summary.income, id: "book.income")
                metric("结余", amount: summary.balance, id: "book.balance")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.45)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .foregroundStyle(.white)
        .background(LedgerStyle.forest, in: RoundedRectangle(cornerRadius: 26))
    }

    private var spending: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("本月支出")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.82))
            Text(LedgerMoney.display(summary.spent))
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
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
                .font(.subheadline.weight(.bold))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.12), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(next == nil)
        .accessibilityIdentifier(step < 0 ? "book.previousMonth" : "book.nextMonth")
    }

    private func metric(_ title: String, amount: Decimal, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.82))
            Text(LedgerMoney.display(amount))
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// 用同一套坐标描画山丘和小屋，长金额或大字体优先保留数字空间。
private struct Hillside: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 126, size.height / 78)
            guard scale > 0.5 else { return }
            context.translateBy(x: size.width - 126 * scale, y: size.height - 78 * scale)
            context.scaleBy(x: scale, y: scale)
            let mint = Color(red: 0.59, green: 0.83, blue: 0.68)
            let tea = Color(red: 0.27, green: 0.59, blue: 0.43)
            context.fill(Path(ellipseIn: CGRect(x: 83, y: 2, width: 29, height: 29)), with: .color(LedgerStyle.honey))
            var house = Path()
            house.addLines([CGPoint(x: 42, y: 36), CGPoint(x: 62, y: 18), CGPoint(x: 82, y: 36),
                            CGPoint(x: 82, y: 61), CGPoint(x: 42, y: 61)])
            context.fill(house, with: .color(Color(red: 1, green: 0.96, blue: 0.83)))
            var roof = Path()
            roof.addLines([CGPoint(x: 37, y: 36), CGPoint(x: 62, y: 14), CGPoint(x: 87, y: 36)])
            context.stroke(roof, with: .color(.orange), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            context.fill(Path(roundedRect: CGRect(x: 57, y: 36, width: 11, height: 19), cornerRadius: 5),
                         with: .color(LedgerStyle.forest))
            context.fill(Path(ellipseIn: CGRect(x: 17, y: 28, width: 15, height: 30)), with: .color(mint))
            context.fill(Path(CGRect(x: 23, y: 45, width: 3, height: 20)), with: .color(tea))
            var far = Path()
            far.move(to: CGPoint(x: 11, y: 72))
            far.addQuadCurve(to: CGPoint(x: 124, y: 72), control: CGPoint(x: 99, y: 13))
            context.fill(far, with: .color(tea))
            var near = Path()
            near.move(to: CGPoint(x: 0, y: 72))
            near.addQuadCurve(to: CGPoint(x: 102, y: 72), control: CGPoint(x: 36, y: 34))
            context.fill(near, with: .color(mint))
        }
    }
}

struct CategoryStatistics: View {
    let summary: LedgerSummary

    var body: some View {
        breakdown(expense: true)
        breakdown(expense: false)
    }

    @ViewBuilder private func breakdown(expense: Bool) -> some View {
        let categories = summary.categories(expense: expense)
        if !categories.isEmpty {
            Section(expense ? "支出分类" : "收入分类") {
                ForEach(categories) { category in
                    HStack(spacing: 12) {
                        CategoryIcon(category: category.id)
                        VStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Text(category.id).font(.headline)
                                Text(percentage(category.share))
                                    .foregroundStyle(.secondary).font(.caption)
                                Spacer(minLength: 0)
                                Text(LedgerMoney.display(category.amount))
                                    .font(.subheadline.monospacedDigit().weight(.medium))
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            ProgressView(value: NSDecimalNumber(decimal: category.share).doubleValue)
                                .tint(LedgerCategory.appearance(category.id).color)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("stats.\(expense ? "expense" : "income").\(category.id)")
                }
                .listRowBackground(LedgerStyle.surface)
            }
        }
    }

    private func percentage(_ share: Decimal) -> String {
        if share < 0.001 { return "<0.1%" }
        return share.formatted(.percent.precision(.fractionLength(0...1)))
    }
}
