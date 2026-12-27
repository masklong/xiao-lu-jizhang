import SwiftUI

enum LedgerTab: String {
    case details, analysis, budget, assets

    var title: String {
        switch self {
        case .details: return "小鹿记账"
        case .analysis: return "图表分析"
        case .budget: return "预算管家"
        case .assets: return "资产管家"
        }
    }
}

// 每页都能直接记一笔。动作按钮和页面切换分开，取消后仍停留在原页面。
struct LedgerNavigation: View {
    @EnvironmentObject private var store: Store
    @Binding var tab: LedgerTab
    let add: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(.details, title: "明细", symbol: "list.bullet.rectangle", id: "book.details")
            item(.analysis, title: "图表", symbol: "chart.bar", id: "book.stats")
            Button(action: add) {
                VStack(spacing: 2) {
                    Image(systemName: "plus")
                        .font(.title2.bold())
                        .frame(width: 44, height: 38)
                        .background(LedgerStyle.honey, in: RoundedRectangle(cornerRadius: 15))
                        .foregroundStyle(LedgerStyle.forest)
                    Text("记一笔").font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .contentShape(Rectangle())
            }
            .disabled(store.busy)
            .accessibilityIdentifier("book.add")
            item(.budget, title: "预算", symbol: "chart.pie", id: "book.budget")
            item(.assets, title: "资产", symbol: "wallet.bifold", id: "book.assets")
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(LedgerStyle.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private func item(_ value: LedgerTab, title: String, symbol: String, id: String) -> some View {
        let active = tab == value
        return Button {
            tab = value
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .symbolVariant(active ? .fill : .none)
                    .font(.system(size: 20, weight: .medium))
                    .frame(height: 26)
                Text(title).font(.caption.weight(active ? .bold : .medium))
            }
            .foregroundStyle(active ? LedgerStyle.accent : LedgerStyle.ink.opacity(0.66))
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
