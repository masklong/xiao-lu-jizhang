import SwiftUI

// 在同一呈现层解析锚点，输入区跟随键盘和滚动。离场副本不参与触控或读屏。
enum EntryAnchor: Hashable {
    case amount, book
    case category(String)
}

struct EntryAnchors: PreferenceKey {
    static var defaultValue: [EntryAnchor: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [EntryAnchor: Anchor<CGRect>], nextValue: () -> [EntryAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func entryAnchor(_ key: EntryAnchor) -> some View {
        anchorPreference(key: EntryAnchors.self, value: .bounds) { [key: $0] }
    }
}

struct EntryFlight: Identifiable {
    let id = UUID()
    let category: String
    let expense: Bool
}

struct EntryFlightLayer: View {
    let flight: EntryFlight
    let start: CGPoint
    let end: CGPoint
    var onArrival: (() -> Void)?
    @State private var arrived = false

    var body: some View {
        CategoryIcon(category: flight.category, expense: flight.expense, selected: true)
            .shadow(color: LedgerStyle.shadow.opacity(0.16), radius: 6, y: 4)
            .scaleEffect(arrived ? 0.6 : 1)
            .position(arrived ? end : start)
            .opacity(arrived ? 0 : 1)
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear {
                withAnimation(LedgerMotion.liquid.animation(reduceMotion: false), completionCriteria: .removed) {
                    arrived = true
                } completion: {
                    onArrival?()
                }
            }
    }
}

// 编辑器是系统弹层。保存确认并收起后，从原输入区方向飞向当前账本。
struct BookLanding: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let flight: EntryFlight?
    let hidden: Bool

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(EntryAnchors.self) { positions in
            if let flight, !hidden, !reduced {
                GeometryReader { proxy in
                    let target = positions[.book].map { proxy[$0] }
                    let start = CGPoint(x: proxy.size.width / 2, y: proxy.size.height * 0.68)
                    let fallback = CGPoint(x: proxy.size.width / 2, y: 32)
                    let end = target.flatMap { frame -> CGPoint? in
                        guard frame.midY > 0 && frame.midY < proxy.size.height else { return nil }
                        return CGPoint(x: frame.midX, y: frame.midY)
                    } ?? fallback
                    EntryFlightLayer(flight: flight, start: start, end: end).id(flight.id)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

extension View {
    @ViewBuilder func splitSource(_ space: Namespace.ID, reduced: Bool) -> some View {
        if #available(iOS 18, *), !reduced {
            matchedTransitionSource(id: "split", in: space)
        } else { self }
    }

    @ViewBuilder func splitDestination(_ space: Namespace.ID, reduced: Bool) -> some View {
        if #available(iOS 18, *), !reduced {
            navigationTransition(.zoom(sourceID: "split", in: space))
        } else { self }
    }
}
