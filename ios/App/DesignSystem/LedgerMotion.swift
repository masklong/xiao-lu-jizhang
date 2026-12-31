import SwiftUI

// 动画只跟随离散变化。输入、滚动、拖动和窗口尺寸直接使用系统事务。
enum LedgerMotion: CaseIterable {
    case press, feedback, selection, change, reveal, accountPanel, accountFlight, liquid, openBook, closeBook

    func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        switch self {
        case .press: return .smooth(duration: 0.09)
        case .feedback: return .smooth(duration: 0.14)
        case .selection: return .snappy(duration: 0.19, extraBounce: -0.1)
        case .change: return .smooth(duration: 0.22)
        case .reveal: return .smooth(duration: 0.24)
        case .accountPanel: return .smooth(duration: 0.30)
        case .accountFlight: return .smooth(duration: 0.36)
        case .liquid: return .smooth(duration: 0.40)
        case .openBook: return .smooth(duration: 0.56)
        case .closeBook: return .smooth(duration: 0.42)
        }
    }
}

extension AnyTransition {
    static var ledgerReveal: Self {
        .asymmetric(insertion: .offset(y: 6).combined(with: .opacity), removal: .opacity)
    }

    static var ledgerCheck: Self {
        .scale(scale: 0.82).combined(with: .opacity)
    }
}

extension View {
    func ledgerMotion<Value: Equatable>(_ kind: LedgerMotion = .change, value: Value) -> some View {
        modifier(LedgerChange(kind: kind, value: value))
    }

    func ledgerReplacement<Value: Equatable>(_ value: Value) -> some View {
        contentTransition(.opacity).ledgerMotion(.feedback, value: value)
    }

    func ledgerSymbol<Value: Equatable>(_ value: Value) -> some View {
        modifier(LedgerSymbol(value: value))
    }

    func ledgerNumber(_ value: Decimal?) -> some View {
        modifier(LedgerNumber(value: value))
    }

    func ledgerPress() -> some View {
        buttonStyle(LedgerPressStyle())
    }

    func ledgerPressed(_ pressed: Bool) -> some View {
        modifier(LedgerPressed(pressed: pressed))
    }
}

private struct LedgerChange<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let kind: LedgerMotion
    let value: Value

    func body(content: Content) -> some View {
        content.animation(kind.animation(reduceMotion: reduceMotion), value: value)
    }
}

private struct LedgerSymbol<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(LedgerMotion.feedback.animation(reduceMotion: reduceMotion), value: value)
    }
}

private struct LedgerNumber: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Decimal?

    // 仅用近似值判断滚动方向，显示文本仍按分精确计算。切换隐私时两端都不做插值。
    private var transition: ContentTransition {
        guard !reduceMotion, let value else { return .identity }
        return .numericText(value: NSDecimalNumber(decimal: value).doubleValue)
    }

    func body(content: Content) -> some View {
        content
            .contentTransition(transition)
            .animation(LedgerMotion.change.animation(reduceMotion: reduceMotion), value: value)
            .transaction(value: value == nil) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }
}

private struct LedgerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.ledgerPressed(configuration.isPressed)
    }
}

private struct LedgerPressed: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pressed: Bool

    func body(content: Content) -> some View {
        let down = enabled && pressed
        let response: LedgerMotion = down ? .press : .feedback
        // 限定在按压反馈上，松开时不会带动同一帧切换的金额、选项或布局。
        content
            .animation(response.animation(reduceMotion: reduceMotion)) { label in
                label.opacity(down ? 0.78 : 1)
                    .scaleEffect(down && !reduceMotion ? 0.98 : 1)
            }
            .hoverEffect(.highlight, isEnabled: enabled && !reduceMotion)
    }
}

// 保留同一图标的中心和占位，连续开合时可原路返回。
struct LedgerChevron: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let expanded: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .animation(LedgerMotion.selection.animation(reduceMotion: reduceMotion), value: expanded)
            .accessibilityHidden(true)
    }
}
