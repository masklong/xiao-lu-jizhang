import SwiftUI

enum LedgerTab: String, CaseIterable {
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

// 页面和弹层归 Book 管理，底栏只维护滚动时的收展和 AI 提示。
struct LedgerNavigation: ViewModifier {
    @EnvironmentObject private var store: Store
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var tab: LedgerTab
    let visible: Bool
    let add: () -> Void
    let todos: () -> Void

    @Namespace private var highlight
    @State private var compact = false
    @State private var scrolling = false
    @State private var showingAI = false

    func body(content: Content) -> some View {
        trackingScroll(content)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if visible {
                    bar.transition(.ledgerReveal)
                }
            }
            .onChange(of: tab) { reset() }
            .onChange(of: visible) { reset() }
            .task(id: scrolling) {
                guard !scrolling, compact else { return }
                do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                compact = false
            }
            .alert("功能开发中", isPresented: $showingAI) {
                Button("知道了", role: .cancel) {}
            }
    }

    private func reset() {
        scrolling = false
        compact = false
    }

    // 只响应主列表的主动滚动，切页、布局变化和下拉刷新都不应收起入口。
    @ViewBuilder private func trackingScroll(_ content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollPhaseChange { _, phase in
                    scrolling = phase == .interacting
                }
                .onScrollGeometryChange(for: Int.self) { geometry in
                    let distance = geometry.contentOffset.y + geometry.contentInsets.top
                    return Int(max(0, distance) / 32)
                } action: { old, new in
                    guard visible, scrolling, !reduceMotion, !voiceOver, height != .compact else { return }
                    compact = new > old
                }
        } else {
            content
        }
    }

    private var bar: some View {
        let landscape = height == .compact
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(ZStackLayout(alignment: .bottom))
        return layout {
            if store.allows(.write) {
                entry
                    .padding(.horizontal, compact ? 62 : 0)
                    .padding(.bottom, compact || landscape ? 0 : 68)
            }
            HStack(spacing: 10) {
                destinations
                if compact { Spacer(minLength: 0) }
                actions
            }
        }
        // 保留展开时的安全区，避免滚到末行后因底栏回位再次遮住内容。
        .frame(maxWidth: landscape ? 720 : 500, minHeight: landscape || !store.allows(.write) ? 60 : 118, alignment: .bottom)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .ledgerPress()
        .ledgerMotion(.change, value: compact)
        .sensoryFeedback(.selection, trigger: tab)
    }

    private var entry: some View {
        Button(action: add) {
            HStack(spacing: 9) {
                Image("ReadingDeer").resizable().scaledToFit().frame(width: 33, height: 33)
                Text("记一笔").font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.5)
                Spacer(minLength: 0)
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(LedgerStyle.onAccent)
                    .frame(width: 32, height: 32)
                    .background { LedgerKey(shape: Circle()) }
                    .overlay {
                        Circle().trim(from: 0, to: 0.40)
                            .stroke(LedgerStyle.signal, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
            }
            .padding(.leading, 13).padding(.trailing, 9)
            .frame(height: compact ? 52 : 50)
            .background { NavigationGlass() }
            .contentShape(Capsule())
        }
        .disabled(store.busy)
        .accessibilityLabel("记一笔")
        .accessibilityIdentifier("book.add")
    }

    private var destinations: some View {
        HStack(spacing: 0) {
            ForEach(LedgerTab.allCases, id: \.self) { destination in
                if (!compact || destination == tab) && (destination != .assets || store.allows(.assets)) {
                    item(destination).transition(.opacity)
                }
            }
        }
        .padding(4)
        .frame(width: compact ? 52 : nil)
        .clipShape(Capsule())
        .background { NavigationGlass() }
        .ledgerMotion(.selection, value: tab)
    }

    private func item(_ destination: LedgerTab) -> some View {
        let active = tab == destination
        let id = destination == .analysis ? "stats" : destination.rawValue
        let color = active ? LedgerStyle.lake : LedgerStyle.ink
        return Button {
            if compact { compact = false }
            else { tab = destination }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: destination.symbol)
                    .symbolVariant(.fill)
                    .symbolRenderingMode(active ? .palette : .monochrome)
                    .foregroundStyle(color, LedgerTone.honey.edge)
                    .font(.system(size: 20, weight: .semibold))
                    .frame(height: 24)
                if !compact && !typeSize.isAccessibilitySize {
                    Text(destination.title).font(.caption.weight(active ? .bold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: compact ? 44 : 52)
            .background {
                if active && !compact {
                    Capsule().fill(LedgerStyle.lake.opacity(0.10))
                        .overlay(Capsule().strokeBorder(LedgerStyle.rim.opacity(0.85), lineWidth: 1))
                        .matchedGeometryEffect(id: "tab", in: highlight)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(compact ? "展开导航" : destination.title)
        .accessibilityShowsLargeContentViewer { Label(destination.title, systemImage: destination.symbol) }
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("book." + id)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if !compact && store.allows(.todos) {
                Button(action: todos) {
                    Image(systemName: "checkmark.square.fill")
                        .font(.system(size: 22, weight: .medium))
                        .frame(width: 52, height: 52)
                        .contentShape(Rectangle())
                }
                .disabled(store.busy)
                .accessibilityLabel("待办事项")
                .accessibilityIdentifier("book.todos")
                .transition(.opacity)
            }
            Button { showingAI = true } label: {
                LedgerAssistantIcon()
                    .frame(width: compact ? 44 : 50, height: compact ? 44 : 50)
                    .contentShape(Circle())
            }
            .accessibilityLabel("AI 助手")
            .accessibilityIdentifier("book.ai")
        }
        .padding(4)
        .clipShape(Capsule())
        .background { NavigationGlass() }
        // 角标叠在胶囊裁切之外。接入 AI 消息前保留预览，开发提示不代表已读。
        .overlay(alignment: .topTrailing) {
            Circle().fill(LedgerStyle.color(0xF32932))
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .frame(width: 15, height: 15)
                .padding(.top, 2)
                .padding(.trailing, 4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// 新系统用原生玻璃采样滚过的内容，旧系统和辅助显示模式沿用项目材质。
private struct NavigationGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if #available(iOS 26, *), !opaque, contrast != .increased {
            Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
        } else {
            LedgerGlass(shape: Capsule())
        }
    }
}
