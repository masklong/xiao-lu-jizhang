import SwiftUI

// 数额更新时轻收再复位，首次展示不自动播放。
struct AmountPulse: ViewModifier {
    let values: [Decimal]
    let active: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(1), trigger: values) { view, scale in
            view.scaleEffect(active ? scale : 1)
        } keyframes: { _ in
            CubicKeyframe(0.955, duration: 0.10)
            CubicKeyframe(1, duration: 0.22)
        }
    }
}

struct BalanceToggle: View {
    @Binding var expanded: Bool
    let title: String
    let identifier: String

    var body: some View {
        Button { expanded.toggle() } label: {
            LedgerChevron(expanded: expanded)
                .font(.caption.bold())
                .frame(width: 26, height: 26).ledgerDisc(tone: LedgerStyle.teal)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityLabel((expanded ? "收起" : "展开") + title)
        .accessibilityIdentifier(identifier)
    }
}

// 结余和净资产都是差额。两个圆只表示方向，明确显示减号和净额。
struct BalanceBreakdown: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let expanded: Bool
    let asset: Bool
    let positive: Decimal
    let negative: Decimal
    let select: (Bool) -> Void

    var body: some View {
        let prefix = asset ? "assets." : "month."
        let plus = LiquidItem(id: prefix + "positive", name: asset ? "总资产" : "收入", amount: positive,
                              symbol: "plus.circle.fill", tint: LedgerStyle.mint)
        let minus = LiquidItem(id: prefix + "negative", name: asset ? "总负债" : "支出", amount: negative,
                               symbol: "minus.circle.fill", tint: LedgerStyle.coral)
        let items = [plus, minus]
        VStack(spacing: 6) {
            if typeSize >= .xxLarge || max(positive, negative) >= 100_000_000 {
                if expanded {
                    ForEach(items) { item in
                        Button { select(item.id == minus.id) } label: {
                            LabeledContent(item.name, value: LedgerMoney.display(item.amount))
                                .foregroundStyle(item.color).frame(minHeight: 44)
                        }
                        .ledgerPress().accessibilityIdentifier("liquid." + item.id)
                    }
                }
            } else {
                LiquidCluster(items: items, expanded: expanded) { select($0 == minus.id) }
            }
            if expanded {
                Text(plus.name + " − " + minus.name + " = " + LedgerMoney.display(positive - negative))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .ledgerNumber(positive - negative)
                    .accessibilityIdentifier(prefix + "difference")
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct AssetContributors: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: AssetSummary
    let debt: Bool
    let select: (String) -> Void

    var body: some View {
        let items = summary.contributors(accounts: store.accounts, debt: debt)
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text(debt ? "负债账户" : "资产账户").font(.subheadline.bold())
            if items.isEmpty {
                Text("暂无计入的账户").font(.footnote).foregroundStyle(LedgerStyle.secondary)
            } else {
                if !typeSize.isAccessibilitySize {
                    LiquidCluster(items: items, select: select)
                }
                ForEach(items) { item in
                    Button { select(item.id) } label: {
                        HStack {
                            Text(item.name).lineLimit(2)
                            Spacer()
                            Text(LedgerMoney.display(item.amount)).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .font(.subheadline).ledgerPress().accessibilityIdentifier("assets.part." + item.id)
                }
            }
        }
    }
}

extension AssetSummary {
    // 正负余额决定归属，排除的账户不参与，已归档但仍计入的账户仍可回查。
    func contributors(accounts: [LedgerAccount], debt: Bool) -> [LiquidItem] {
        accounts.compactMap { account -> LiquidItem? in
            guard account.included, let value = balances[account.id], debt ? value < 0 : value > 0 else { return nil }
            let style = AssetKind.appearance(account.kind)
            return LiquidItem(id: account.id, name: account.displayName, amount: abs(value), symbol: style.symbol, tint: style.color)
        }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
}
