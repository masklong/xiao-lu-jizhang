import SwiftUI

// 系统提供控件的折射与触控反馈。相邻的玻璃使用同一容器，卡片与流水只用内容材质。
struct LedgerGlassGroup<Content: View>: View {
    let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 6, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    func ledgerScene() -> some View {
        background { LedgerBackdrop().ignoresSafeArea() }
    }

    func ledgerPanel(radius: CGFloat = 24) -> some View {
        background { LedgerPanelBackground(radius: radius, hero: false) }
    }

    func ledgerHero() -> some View {
        background { LedgerPanelBackground(radius: 30, hero: true) }
    }

    func ledgerGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = true) -> some View {
        modifier(LedgerGlassControl(shape: shape, tint: tint, interactive: interactive))
    }

    @ViewBuilder func ledgerPrimaryButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent).controlSize(.large).tint(LedgerStyle.action)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .controlSize(.large).tint(LedgerStyle.action)
        }
    }
}

private struct LedgerGlassControl<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let tint: Color?
    let interactive: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *), !opaque {
            content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            content
                .background {
                    if opaque {
                        shape.fill(LedgerStyle.surface)
                    } else {
                        shape.fill(.regularMaterial)
                    }
                    if let tint { shape.fill(tint) }
                }
                .overlay {
                    shape.stroke(contrast == .increased ? LedgerStyle.ink.opacity(0.45) : LedgerStyle.rim,
                                 lineWidth: contrast == .increased ? 1.5 : 0.8)
                        .allowsHitTesting(false)
                }
                .shadow(color: LedgerStyle.shadow, radius: 8, y: 3)
        }
    }
}

// 固定在页面底层的柔和光色。随系统深浅模式变化，滚动内容与悬浮控件之间保持层次。
private struct LedgerBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            LedgerStyle.paper
            if !opaque && contrast == .standard {
                LinearGradient(colors: [LedgerStyle.sky, LedgerStyle.paper, LedgerStyle.sea.opacity(0.42)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [LedgerStyle.sea, .clear], center: UnitPoint(x: 1, y: 0.18),
                               startRadius: 0, endRadius: 355)
                RadialGradient(colors: [LedgerStyle.sunlight.opacity(0.62), .clear], center: .leading,
                               startRadius: 0, endRadius: 286)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LedgerRowBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        LedgerStyle.surface.opacity(opaque || contrast == .increased ? 1 : 0.82)
    }
}

private struct LedgerPanelBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat
    let hero: Bool

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    var body: some View {
        ZStack {
            if opaque || contrast == .increased {
                shape.fill(LedgerStyle.surface)
            } else {
                shape.fill(.thinMaterial)
                shape.fill(LedgerStyle.surface.opacity(hero ? 0.25 : 0.60))
                if hero {
                    // 色彩集中在右侧，给左侧大金额留出足够对比度。
                    LinearGradient(colors: [LedgerStyle.surface.opacity(0.74), LedgerStyle.sea.opacity(0.76),
                                            LedgerStyle.lagoon.opacity(0.72)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    RadialGradient(colors: [LedgerStyle.sunlight, .clear], center: UnitPoint(x: 0.86, y: -0.15),
                                   startRadius: 0, endRadius: 180)
                    LedgerSwell()
                }
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(contrast == .increased ? LedgerStyle.ink.opacity(0.34) : LedgerStyle.rim,
                               lineWidth: contrast == .increased ? 1.5 : 1)
        }
        .shadow(color: LedgerStyle.shadow, radius: hero ? 14 : 8, y: hero ? 6 : 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct LedgerSwell: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            for index in 0..<3 {
                let shift = CGFloat(index) * 0.17
                var wave = Path()
                wave.move(to: CGPoint(x: w * 0.12, y: h * (1.03 + shift)))
                wave.addCurve(to: CGPoint(x: w, y: h * (0.05 + shift)),
                              control1: CGPoint(x: w * 0.68, y: h * (0.96 + shift)),
                              control2: CGPoint(x: w * 0.65, y: h * (0.11 + shift)))
                context.stroke(wave, with: .color(.white.opacity(0.26)), lineWidth: 0.85)
                wave.addLine(to: CGPoint(x: w, y: h * 1.4))
                wave.closeSubpath()
                context.fill(wave, with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.18), .white.opacity(0.02), LedgerStyle.lagoon.opacity(0.24)]),
                    startPoint: CGPoint(x: w * 0.6, y: h * 0.2), endPoint: CGPoint(x: w * 0.82, y: h)))
            }
        }
    }
}

// 同组只高亮一个选择，玻璃在选项间连续移动，不叠加两层材质。
extension View {
    func ledgerSelection(_ selected: Bool, in namespace: Namespace.ID? = nil) -> some View {
        modifier(LedgerSelection(selected: selected, namespace: namespace))
    }
}

private struct LedgerSelection: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let selected: Bool
    let namespace: Namespace.ID?

    @ViewBuilder func body(content: Content) -> some View {
        if selected {
            let current = content
                .foregroundStyle(LedgerStyle.ink)
                .ledgerGlass(in: Capsule(), tint: LedgerStyle.accent.opacity(0.16))
            if #available(iOS 26, *), let namespace, !reducedMotion, !opaque {
                current.glassEffectID("selected", in: namespace)
            } else {
                current.overlay {
                    Capsule().strokeBorder(LedgerStyle.accent.opacity(0.48), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
        } else {
            content.foregroundStyle(LedgerStyle.ink.opacity(0.76))
        }
    }
}
