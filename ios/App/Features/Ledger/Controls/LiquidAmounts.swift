import SwiftUI

// 两个相邻圆以相切曲线过渡。轮廓单独作为遮罩，图标和数字始终在清晰层。
private struct Drop {
    let center: CGPoint
    let radius: CGFloat

    func draw(in path: inout Path, after previous: Drop?) {
        guard radius > 0 else { return }
        path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        guard let previous, previous.radius > 0 else { return }
        let dx = center.x - previous.center.x
        let dy = center.y - previous.center.y
        let distance = hypot(dx, dy)
        let gap = distance - radius - previous.radius
        let reach = min(radius, previous.radius) * 0.95
        guard distance > abs(radius - previous.radius), gap < reach else { return }

        let angle = 1.00 * (1 - max(0, gap / reach))
        let a = CGPoint(x: previous.radius * cos(angle), y: previous.radius * sin(angle))
        let b = CGPoint(x: distance - radius * cos(angle), y: radius * sin(angle))
        guard b.x > a.x else { return }
        let handle = (b.x - a.x) * 0.45
        let left = CGPoint(x: a.x + handle, y: max(0, a.y - handle / tan(angle)))
        let right = CGPoint(x: b.x - handle, y: max(0, b.y - handle / tan(angle)))
        var bridge = Path()
        // 与椭圆同向绕行，避免相交区域被非零环绕规则挖空。
        bridge.move(to: b)
        bridge.addCurve(to: a, control1: right, control2: left)
        bridge.addLine(to: CGPoint(x: a.x, y: -a.y))
        bridge.addCurve(to: CGPoint(x: b.x, y: -b.y), control1: CGPoint(x: left.x, y: -left.y),
                        control2: CGPoint(x: right.x, y: -right.y))
        bridge.closeSubpath()
        let transform = CGAffineTransform(translationX: previous.center.x, y: previous.center.y).rotated(by: atan2(dy, dx))
        path.addPath(bridge, transform: transform)
    }
}

// 债务只用绘图比例推算半径，不反推账面数值。跨过零点后单独长出正余额。
private struct DebtShape: Shape {
    var fraction: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let covered = min(1, max(0, fraction))
        let second = abs(1 - fraction)
        let unit = rect.height * 0.47 / sqrt(max(1, fraction))
        let a = unit * sqrt(covered)
        let b = unit * sqrt(second)
        let spacing = min(a, b) * 0.32
        let left = Drop(center: CGPoint(x: rect.midX - b - spacing / 2, y: rect.midY), radius: a)
        let right = Drop(center: CGPoint(x: rect.midX + a + spacing / 2, y: rect.midY), radius: b)
        var path = Path()
        left.draw(in: &path, after: nil)
        right.draw(in: &path, after: left)
        return path
    }
}

struct DebtLiquidPreview: View {
    let debt: Int
    let payment: Int

    var body: some View {
        let remaining = debt - payment
        let tone = remaining < 0 ? LedgerStyle.tangerine : LedgerStyle.coral
        let ratio = CGFloat(payment) / CGFloat(debt)
        let pivot = (sqrt(min(1, ratio)) - sqrt(abs(1 - ratio))) / sqrt(max(1, ratio))
        HStack(spacing: 12) {
            GeometryReader { area in
                let boundary = 0.5 + pivot * 0.47 * area.size.height / area.size.width
                LinearGradient(colors: [payment == 0 ? tone : LedgerStyle.mint, remaining == 0 ? LedgerStyle.mint : tone],
                               startPoint: UnitPoint(x: boundary - 0.08, y: 0.5),
                               endPoint: UnitPoint(x: boundary + 0.08, y: 0.5))
                    .opacity(0.82)
                    .mask(DebtShape(fraction: ratio))
                    .ledgerMotion(.liquid, value: payment)
            }
            .frame(width: 106, height: 62)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                if payment > 0 {
                    line("预计抵扣", value: min(debt, payment), tone: LedgerStyle.mint)
                }
                if remaining == 0 {
                    Label("预计还清", systemImage: "checkmark.circle.fill").foregroundStyle(LedgerStyle.mint)
                } else {
                    line(remaining > 0 ? "预计剩余欠款" : "预计正余额", value: abs(remaining), tone: tone)
                }
            }
            .font(.footnote.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("movement.liquid")
    }

    private func line(_ title: String, value: Int, tone: Color) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { Text(title); Spacer(minLength: 2); amount(value) }.fixedSize()
            VStack(alignment: .leading) { Text(title); amount(value) }
        }
        .foregroundStyle(tone)
    }

    private func amount(_ value: Int) -> some View {
        Text(LedgerMoney.display(Decimal(value))).monospacedDigit().ledgerNumber(Decimal(value))
    }
}

// 分类圆表示归属，数额以文字为准。最多预览四项，完整列表始终保留。
struct LiquidItem: Identifiable, Equatable {
    static let visibleLimit = 4
    let id: String
    let name: String
    let amount: Decimal
    var symbol: String?
    var tint: Color?
    var initials: String?

    var color: Color {
        tint ?? (symbol == nil ? LedgerCategory.appearance(id).color : LedgerStyle.teal)
    }
}

private struct ClusterShape: Shape {
    var count: CGFloat
    var spread: CGFloat
    var targeted: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(count, .init(spread, targeted)) }
        set { count = newValue.first; spread = newValue.second.first; targeted = newValue.second.second }
    }

    // 轮廓和文字共用直径，兼容窄屏和零宽试排。
    static func diameter(width: CGFloat, count: CGFloat) -> CGFloat {
        min(98, max(0, width) / max(1, count * 1.1))
    }

    func drop(_ index: Int, in rect: CGRect) -> Drop {
        let size = Self.diameter(width: rect.width, count: count)
        let offset = CGFloat(index) - (count - 1) / 2
        let growth = min(1, max(0, count - CGFloat(index)))
        // 新圆从相邻圆内长出，移除时沿原路径收回。
        let x = rect.midX + (offset - (1 - growth)) * size * 1.07
        let y = rect.midY + (index.isMultiple(of: 2) ? 1 : -1) * min(1, count - 1) * 8 + targeted * 6
        let point = CGPoint(x: 21 + (x - 21) * spread, y: -22 + (y + 22) * spread)
        return Drop(center: point, radius: (21 + (size / 2 - 21) * spread + 3 * targeted) * growth)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        var previous: Drop?
        for index in 0..<LiquidItem.visibleLimit {
            let current = drop(index, in: rect)
            current.draw(in: &path, after: previous)
            previous = current
        }
        return path
    }
}

struct LiquidCluster: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.accessibilityReduceMotion) private var reduced
    let items: [LiquidItem]
    var expanded = true
    var fromParent = false
    var targeted = false
    let select: (String) -> Void

    var body: some View {
        let visible = Array(items.prefix(LiquidItem.visibleLimit))
        let count = CGFloat(visible.count)
        let geometry = ClusterShape(count: count, spread: expanded ? 1 : 0, targeted: targeted ? 1 : 0)
        GeometryReader { area in
            let rect = CGRect(origin: .zero, size: area.size)
            let diameter = ClusterShape.diameter(width: area.size.width, count: count)
            ZStack(alignment: .topLeading) {
                let colors = visible.map(\.color)
                ZStack {
                    LedgerStyle.surface
                    LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                        .opacity(solid ? 0 : 0.17)
                }
                .mask(geometry)
                .shadow(color: LedgerStyle.shadow.opacity(0.09), radius: 5, y: 3)
                ForEach(Array((expanded ? visible : []).enumerated()), id: \.element.id) { index, item in
                    let point = geometry.drop(index, in: rect).center
                    let origin = fromParent ? CGPoint(x: 21, y: -22) : CGPoint(x: rect.midX, y: point.y)
                    Button { select(item.id) } label: {
                        VStack(spacing: 1) {
                            if diameter >= 76 {
                                if let initials = item.initials {
                                    Text(initials).font(.caption.bold()).foregroundStyle(item.color)
                                        .frame(width: 26, height: 26).ledgerDisc(tone: item.color)
                                } else if let symbol = item.symbol {
                                    Image(systemName: symbol).foregroundStyle(item.color).frame(height: 26)
                                } else {
                                    CategoryIcon(category: item.id).scaleEffect(0.66).frame(height: 26)
                                }
                            }
                            Text(item.name).font(.caption2.weight(.medium))
                            Text(LedgerMoney.display(item.amount))
                                .font(.system(.footnote, design: .rounded, weight: .bold).monospacedDigit())
                                .ledgerNumber(item.amount)
                        }
                        .foregroundStyle(LedgerStyle.ink)
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(width: diameter * 0.89, height: diameter)
                        .contentShape(Circle())
                    }
                    .ledgerPress()
                    .accessibilityIdentifier(item.id.isEmpty ? "split.remaining" : "liquid." + item.id)
                    .position(point)
                    .transition(reduced ? .identity : .offset(x: origin.x - point.x, y: origin.y - point.y).combined(with: .opacity))
                }
            }
            .opacity(expanded ? 1 : 0)
            .ledgerMotion(.liquid, value: expanded)
            .ledgerMotion(.liquid, value: visible.map(\.id))
            .ledgerMotion(.selection, value: targeted)
        }
        .frame(height: expanded ? 124 : 0)
        .modifier(AmountPulse(values: visible.map(\.amount), active: expanded && !reduced))
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
    }
}
