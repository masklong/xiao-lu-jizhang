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

// 让滚动内容从操作栏下方经过，系统为 iOS 26 的玻璃自动处理滚动边缘。
extension View {
    @ViewBuilder func ledgerBars<Header: View, Dock: View>(
        @ViewBuilder header: () -> Header,
        @ViewBuilder dock: () -> Dock
    ) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: header)
                .safeAreaBar(edge: .bottom, spacing: 0, content: dock)
        } else {
            safeAreaInset(edge: .top, spacing: 0) {
                header().background(.thinMaterial, ignoresSafeAreaEdges: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                dock().background { LegacyDockEdge() }
            }
        }
    }
}

// 旧系统没有自动滚动边缘效果，渐隐底图让穿过控件间隔的文字自然退场。
private struct LegacyDockEdge: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        Group {
            if opaque {
                LedgerStyle.paper
            } else {
                Rectangle().fill(.regularMaterial)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                                 .init(color: .black, location: 0.38)],
                                         startPoint: .top, endPoint: .bottom))
                    .padding(.top, -24)
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }
}

// 中间的记一笔始终是独立操作，取消后保留用户所在的页面。
struct LedgerNavigation: View {
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var tab: LedgerTab
    let add: () -> Void
    @Namespace private var highlight

    var body: some View {
        LedgerGlassGroup(spacing: 6) {
            HStack(spacing: 10) {
                pair {
                    item(.details, title: "明细", symbol: "list.bullet.rectangle", id: "book.details")
                    item(.analysis, title: "图表", symbol: "chart.bar", id: "book.stats")
                }
                Button(action: add) {
                    VStack(spacing: 0) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: "plus").font(.system(size: 22, weight: .bold, design: .rounded))
                        }
                        Text("记一笔").font(.caption2.bold())
                            .lineLimit(1).minimumScaleFactor(0.38)
                            .frame(maxWidth: 54)
                    }
                    .foregroundStyle(LedgerStyle.forest)
                    .frame(width: 62, height: 62)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .ledgerGlass(in: Circle(), tint: LedgerStyle.honey)
                .disabled(store.busy)
                .accessibilityLabel("记一笔")
                .accessibilityIdentifier("book.add")
                pair {
                    item(.budget, title: "预算", symbol: "chart.pie", id: "book.budget")
                    item(.assets, title: "资产", symbol: "wallet.pass", id: "book.assets")
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func pair<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0) {
            content()
        }
        .padding(4)
        .ledgerGlass(in: Capsule(), interactive: false)
    }

    private func item(_ value: LedgerTab, title: String, symbol: String, id: String) -> some View {
        let active = tab == value
        return Button {
            tab = value
        } label: {
            VStack(spacing: 3) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: symbol)
                        .symbolVariant(active ? .fill : .none)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(height: 23)
                }
                Text(title).font(.caption.weight(active ? .bold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.42)
            }
            .foregroundStyle(active ? LedgerStyle.accent : LedgerStyle.ink)
            .frame(maxWidth: .infinity, minHeight: 51)
            .background {
                if active {
                    Capsule().fill(LedgerStyle.accent.opacity(0.14))
                        .matchedGeometryEffect(id: "tab", in: highlight)
                }
            }
            .animation(reducedMotion ? nil : .smooth(duration: 0.28), value: tab)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
