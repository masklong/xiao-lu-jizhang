import SwiftUI

enum LedgerTab: String {
    case details, analysis, budget, assets

    var title: String {
        switch self {
        case .details: return "明细"
        case .analysis: return "图表"
        case .budget: return "预算"
        case .assets: return "资产"
        }
    }

    var symbol: String {
        switch self {
        case .details: return "list.bullet.rectangle"
        case .analysis: return "chart.bar"
        case .budget: return "chart.pie"
        case .assets: return "wallet.pass"
        }
    }
}

// 四个目的地共用图标基线，居中的记账键独立执行操作，不改变所选页面。
struct LedgerNavigation: View {
    @EnvironmentObject private var store: Store
    @Binding var tab: LedgerTab
    let add: () -> Void
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 0) {
            item(.details)
            item(.analysis)
            Button(action: add) {
                Image(systemName: "plus")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .foregroundStyle(LedgerStyle.forest)
                    .frame(width: 52, height: 46)
                    .background(LedgerStyle.honey, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .contentShape(Rectangle())
            }
            .disabled(store.busy)
            .accessibilityLabel("记一笔")
            .accessibilityIdentifier("book.add")
            item(.budget)
            item(.assets)
        }
        .ledgerPress()
        .ledgerMotion(.selection, value: tab)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(LedgerStyle.surface.ignoresSafeArea(edges: .bottom))
        .sensoryFeedback(.selection, trigger: tab)
    }

    private func item(_ destination: LedgerTab) -> some View {
        let active = tab == destination
        let id = destination == .analysis ? "stats" : destination.rawValue
        return Button {
            guard tab != destination else { return }
            tab = destination
        } label: {
            VStack(spacing: 3) {
                Image(systemName: destination.symbol)
                    .symbolVariant(active ? .fill : .none)
                    .ledgerSymbol(active)
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 26)
                    .background {
                        if active {
                            Capsule().fill(LedgerStyle.accent.opacity(0.12))
                                .matchedGeometryEffect(id: "tab", in: highlight)
                        }
                    }
                Text(destination.title).font(.caption.weight(active ? .bold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? LedgerStyle.accent : LedgerStyle.secondary)
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(destination.title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("book." + id)
    }
}
