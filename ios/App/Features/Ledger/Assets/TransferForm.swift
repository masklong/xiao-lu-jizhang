import SwiftUI

enum TransferSide: Hashable {
    case source, destination

    var title: String { self == .source ? "转出账户" : "转入账户" }
    var opposite: Self { self == .source ? .destination : .source }
}

// 两端共用编辑器坐标。滚动、键盘收放或字号变化时，落点跟随当前账户位置。
private enum TransferAnchor: Hashable {
    case card
    case icon(TransferSide)
}

private struct AccountPositions: PreferenceKey {
    static let defaultValue: [TransferAnchor: Anchor<CGRect>] = [:]

    static func reduce(value: inout [TransferAnchor: Anchor<CGRect>], nextValue: () -> [TransferAnchor: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct TransferForm<Content: View>: View {
    let accounts: [LedgerAccount]
    let balances: [String: Decimal]
    let movement: LedgerMovement?
    @Binding var source: String
    @Binding var destination: String
    @Binding var selecting: TransferSide?
    @ViewBuilder let content: Content

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var space
    @State private var reversed = false
    @State private var flight: AccountFlight?
    @AccessibilityFocusState private var focusedSide: TransferSide?

    private var vertical: Bool { typeSize >= .xxLarge }

    private func account(_ side: TransferSide) -> LedgerAccount? {
        let id = side == .source ? source : destination
        return accounts.first { $0.id == id }
    }

    private var guidance: String? {
        guard accounts.count >= 2 else { return "可用账户不足两个，请先添加或恢复账户。" }
        guard let from = account(.source), let to = account(.destination) else {
            return "所选账户已归档或移除，请重新选择。"
        }
        if AssetKind.isCredit(from.kind), !AssetKind.isCredit(to.kind) {
            return "要还款？点中间的箭头对调账户。"
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                endpoints
                if let guidance {
                    Text(guidance).font(.footnote).foregroundStyle(LedgerStyle.secondary)
                }
                content
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .allowsHitTesting(selecting == nil)
        .accessibilityHidden(selecting != nil)
        .overlayPreferenceValue(AccountPositions.self) { anchors in
            GeometryReader { area in
                let frames = anchors.mapValues { area[$0] }
                if let side = selecting {
                    picker(side, frame: frames[.icon(side)] ?? .zero, cardBottom: frames[.card]?.maxY ?? 0,
                           size: area.size)
                }
                if let flight, !reduceMotion {
                    AccountFlightLayer(flight: flight, frames: frames) {
                        if self.flight?.id == flight.id { self.flight = nil }
                    }
                    .id(flight.id)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .coordinateSpace(name: space)
        .onChange(of: reduceMotion) { _, _ in flight = nil }
        .onChange(of: accounts) { _, _ in flight = nil }
    }

    private var endpoints: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
        return layout {
            endpoint(.source)
            Button(action: swap) {
                Label("互换转出与转入账户", systemImage: vertical ? "arrow.up.arrow.down" : "arrow.left.arrow.right")
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .rotationEffect(.degrees(reversed ? 180 : 0))
                    .ledgerMotion(.change, value: reversed)
                    .frame(width: 44, height: 44)
                    .background { LedgerGlass(shape: Circle()) }
            }
            .ledgerPress()
            .disabled(source.isEmpty || destination.isEmpty)
            .accessibilityIdentifier("movement.swap")
            .padding(.top, vertical ? 0 : 22)
            endpoint(.destination)
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .ledgerHero(.ice)
        // 卡片只追加自己的位置，保留两个子图标各自的转场锚点。
        .transformAnchorPreference(key: AccountPositions.self, value: .bounds) { positions, bounds in
            positions[.card] = bounds
        }
    }

    private func endpoint(_ side: TransferSide) -> some View {
        let selected = account(side)
        let layout = vertical ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 6))
        return Button {
            flight = nil
            withAnimation(LedgerMotion.accountPanel.animation(reduceMotion: reduceMotion)) { selecting = side }
        } label: {
            layout {
                if !vertical { role(side) }
                AssetKindIcon(kind: selected?.kind ?? "other")
                    .id(selected?.id)
                    .opacity(flight?.accounts[side]?.id == selected?.id && selected != nil ? 0 : 1)
                    .anchorPreference(key: AccountPositions.self, value: .bounds) { [.icon(side): $0] }
                VStack(alignment: vertical ? .leading : .center, spacing: 5) {
                    if vertical { role(side) }
                    HStack(spacing: 4) {
                        Text(selected?.name ?? "请选择账户")
                            .font(.headline).lineLimit(vertical ? nil : 2).minimumScaleFactor(0.8)
                            .ledgerReplacement(selected?.id)
                        LedgerChevron(expanded: selecting == side).font(.caption.bold())
                    }
                    if let selected, let balance = balances[selected.id] {
                        let delta = movement.flatMap { AssetBalance.changes($0).first { $0.id == selected.id }?.amount }
                        TransferPreview(balance: balance, delta: delta,
                                        repayment: side == .destination && AssetKind.isCredit(selected.kind))
                            .id(selected.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: vertical ? .leading : .center)
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityFocused($focusedSide, equals: side)
        .accessibilityIdentifier(side == .source ? "movement.from" : "movement.to")
    }

    private func role(_ side: TransferSide) -> some View {
        Text(side.title).font(.caption.weight(.medium)).foregroundStyle(LedgerStyle.secondary)
    }

    // 优先露出整张账户卡。搜索键盘挤压可用空间时，浮层上移并保留可滚动的结果。
    @ViewBuilder private func picker(_ side: TransferSide, frame: CGRect, cardBottom: CGFloat, size: CGSize) -> some View {
        let available = max(0, size.height - 12)
        let minimum = min(260, available * 0.8)
        let top = min(max(8, cardBottom + 6), available - minimum)
        let height = min(available - top, TransferPicker.idealHeight(count: accounts.count))
        let origin = UnitPoint(x: frame.midX / max(1, size.width), y: frame.midY / max(1, height))
        let unfold = AnyTransition.scale(scale: 0.12, anchor: origin).combined(with: .opacity)
        Color.clear.contentShape(Rectangle())
            .onTapGesture { close(side) }
            // 透明遮罩应在关闭时立即退出，避免收起动画期间拦截换向和再次选择。
            .transition(.identity)
            .accessibilityHidden(true)
        TransferPicker(side: side, accounts: accounts, balances: balances, current: account(side)?.id,
                       opposite: account(side.opposite)?.id, space: space, cancel: { close(side) }) { selected, origin in
            choose(selected, at: origin, for: side)
        }
        .frame(height: height)
        .padding(.horizontal, 22)
        .offset(y: top)
        .transition(reduceMotion ? .identity : unfold)
        .zIndex(1)
    }

    private func close(_ side: TransferSide) {
        withAnimation(LedgerMotion.change.animation(reduceMotion: reduceMotion)) { selecting = nil }
        focusedSide = side
    }

    // 选中另一端与点击箭头使用同一个对调操作，动画结束只清理图标副本。
    private func choose(_ selected: LedgerAccount, at origin: CGPoint?, for side: TransferSide) {
        guard selecting == side, accounts.contains(where: { $0.id == selected.id }) else { return }
        close(side)
        if selected.id == account(side.opposite)?.id {
            swap()
        } else if selected.id != account(side)?.id {
            if !reduceMotion, let origin {
                flight = AccountFlight(accounts: [side: selected], origin: origin)
            }
            if side == .source { source = selected.id }
            else { destination = selected.id }
        }
    }

    private func swap() {
        if !reduceMotion, let from = account(.source), let to = account(.destination) {
            flight = AccountFlight(accounts: [.source: to, .destination: from], origin: nil)
        }
        let previous = source
        source = destination
        destination = previous
        reversed.toggle()
    }
}

// 已校验的金额才进入预计值。换账户时重建数字视图，避免跨账户插值。
private struct TransferPreview: View {
    let balance: Decimal
    let delta: Decimal?
    let repayment: Bool

    private var value: Decimal { balance + (delta ?? 0) }

    private var caption: String {
        if delta == nil { return balance < 0 ? "当前欠款" : "当前余额" }
        if repayment {
            if value == 0 { return "预计还清" }
            return value < 0 ? "剩余欠款" : "预计正余额"
        }
        return value < 0 ? "转后欠款" : "转后余额"
    }

    private var color: Color {
        guard repayment, delta != nil else { return LedgerStyle.ink }
        if value > 0 { return LedgerStyle.tangerine }
        return value == 0 ? LedgerStyle.mint : LedgerStyle.ink
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(caption).font(.caption).foregroundStyle(LedgerStyle.secondary).ledgerReplacement(caption)
            Text(LedgerMoney.display(abs(value)))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.55)
                .ledgerNumber(value)
        }
        .accessibilityElement(children: .combine)
    }
}

// 单选从列表行起飞，对调则从对侧起飞。副本只携带图标，不能点击或朗读。
private struct AccountFlight: Identifiable {
    let id = UUID()
    let accounts: [TransferSide: LedgerAccount]
    let origin: CGPoint?
}

private struct AccountFlightLayer: View {
    let flight: AccountFlight
    let frames: [TransferAnchor: CGRect]
    let finish: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        ZStack {
            ForEach([TransferSide.source, .destination], id: \.self) { side in
                if let account = flight.accounts[side], let end = frames[.icon(side)],
                   let start = flight.origin ?? frames[.icon(side.opposite)].map({ CGPoint(x: $0.midX, y: $0.midY) }) {
                    AssetKindIcon(kind: account.kind)
                        .modifier(AccountArc(start: start, end: CGPoint(x: end.midX, y: end.midY),
                                             picking: flight.origin != nil, progress: progress))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zIndex(2)
        .onAppear {
            withAnimation(LedgerMotion.accountFlight.animation(reduceMotion: false)) {
                progress = 1
            } completion: {
                finish()
            }
        }
    }
}

// 垂直排布时改为左右避让，防止两个图标在中点重合。
private struct AccountArc: AnimatableModifier {
    let start: CGPoint
    let end: CGPoint
    let picking: Bool
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let bend = 4 * progress * (1 - progress)
        let radius = picking ? 24.0 : 34.0
        let factor = radius * bend / max(hypot(dx, dy), 1)
        content
            .scaleEffect(picking ? 0.86 + progress * 0.14 : 1)
            .position(x: start.x + progress * dx + dy * factor, y: start.y + progress * dy - dx * factor)
    }
}
