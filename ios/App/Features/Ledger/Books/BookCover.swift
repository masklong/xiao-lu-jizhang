import SwiftUI

// 由封面图案确定色相。新建预览、账本架、明细卡共用，同一本账不会因排序而变色。
struct CoverDesign: Identifiable {
    let title: String
    let symbol: String
    let tone: LedgerTone
    var id: String { symbol }

    static let choices = [
        CoverDesign(title: "日常", symbol: "book.closed.fill", tone: .mint),
        CoverDesign(title: "家庭", symbol: "house.fill", tone: .blue),
        CoverDesign(title: "旅行", symbol: "airplane", tone: .honey),
        CoverDesign(title: "育儿", symbol: "teddybear.fill", tone: .peach),
        CoverDesign(title: "装修", symbol: "paintbrush.fill", tone: .ice),
        CoverDesign(title: "宠物", symbol: "pawprint.fill", tone: .lilac),
        CoverDesign(title: "生意", symbol: "briefcase.fill", tone: .blue),
        CoverDesign(title: "学习", symbol: "graduationcap.fill", tone: .mint),
        CoverDesign(title: "婚礼", symbol: "heart.fill", tone: .peach),
        CoverDesign(title: "汽车", symbol: "car.fill", tone: .ice),
        CoverDesign(title: "运动", symbol: "figure.run", tone: .lilac),
        CoverDesign(title: "礼金", symbol: "gift.fill", tone: .honey)
    ]

    static func tone(for symbol: String) -> LedgerTone {
        choices.first { $0.symbol == symbol }?.tone ?? .blue
    }
}

// 右侧指槽露出内页和珠光书签，内外两圈倒角共用同一条轮廓。
private struct CoverOutline: InsettableShape {
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> CoverOutline { CoverOutline(inset: inset + amount) }

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: inset, dy: inset)
        let radius = max(0, rect.width * 0.17 - inset)
        let notch = rect.width * 0.112 + inset
        let l = box.minX, r = box.maxX, t = box.minY, b = box.maxY
        var path = Path()
        path.move(to: CGPoint(x: l + radius, y: t))
        path.addArc(tangent1End: CGPoint(x: r, y: t), tangent2End: CGPoint(x: r, y: box.midY), radius: radius)
        path.addLine(to: CGPoint(x: r, y: box.midY - notch))
        path.addArc(center: CGPoint(x: r, y: box.midY), radius: notch,
                    startAngle: .degrees(-90), endAngle: .degrees(-270), clockwise: true)
        path.addArc(tangent1End: CGPoint(x: r, y: b), tangent2End: CGPoint(x: box.midX, y: b), radius: radius)
        path.addArc(tangent1End: CGPoint(x: l, y: b), tangent2End: CGPoint(x: l, y: box.midY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: l, y: t), tangent2End: CGPoint(x: box.midX, y: t), radius: radius)
        path.closeSubpath()
        return path
    }
}

struct BookCover: View, Animatable {
    let symbol: String
    var opening: Double = 0
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var animatableData: Double {
        get { opening }
        set { opening = newValue }
    }

    private var tone: LedgerTone { CoverDesign.tone(for: symbol) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width * 0.94
            let page = RoundedRectangle(cornerRadius: width * 0.17, style: .continuous)
            ZStack {
                page.fill(tone.edge)
                page.fill(.white)
                    .padding(width * 0.028)
                    .overlay {
                        if opening > 0 { artwork(width).opacity(opening) }
                    }
                // 半圆处露出一小段反光的书签。
                Capsule().fill(LinearGradient(colors: [.white, tone.face, .white, LedgerTone.mint.face,
                                                      LedgerTone.lilac.face, .white],
                                              startPoint: .top, endPoint: .bottom))
                    .frame(width: width * 0.2, height: width * 0.34)
                    .offset(x: width * 0.46)
                jacket(width)
                    .shadow(color: Color.black.opacity(0.15 * opening), radius: width * 0.045,
                            x: -width * 0.045 * opening, y: width * 0.035 * opening)
                    .rotation3DEffect(.degrees(-148 * opening), axis: (0, 1, 0), anchor: .leading, perspective: 0.33)
            }
            .frame(width: width, height: geometry.size.height)
            .shadow(color: LedgerStyle.shadow.opacity(0.18), radius: width * 0.068, y: width * 0.067)
        }
        .aspectRatio(0.86, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func artwork(_ width: CGFloat) -> some View {
        ZStack {
            // 同心弧线印在纸上，盖板翻起时图案从磨砂过渡到清晰。
            ForEach(0..<3) { index in
                let diameter = width * (0.77 - CGFloat(index) * 0.15)
                Circle().trim(from: 0.5, to: 1)
                    .stroke(tone.edge.opacity(0.23 + Double(index) * 0.1),
                            style: StrokeStyle(lineWidth: width * 0.061, lineCap: .round))
                    .frame(width: diameter, height: diameter)
            }
            if symbol == "house.fill" {
                Image("ReadingDeer").resizable().scaledToFit().saturation(0.65)
                    .frame(width: width * 0.69)
                    .offset(y: width * 0.08)
            } else {
                Image(systemName: symbol)
                    .resizable().scaledToFit()
                    .foregroundStyle(tone.edge)
                    .frame(width: width * 0.48, height: width * 0.48)
                    .offset(y: width * 0.06)
            }
        }
    }

    private func jacket(_ width: CGFloat) -> some View {
        let shape = CoverOutline()
        let frost = !opaque && contrast != .increased && width > 62
        let blur = width * (symbol == "house.fill" ? 0.009 : 0.018)
        return ZStack {
            shape.fill(LinearGradient(colors: [.white, tone.face, tone.edge],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            if opening < 0.61 {
                artwork(width)
                    .blur(radius: frost ? blur : 0)
                shape.fill(tone.face.opacity(frost ? 0.28 : 0))
                Image(systemName: symbol)
                    .font(.system(size: width * 0.105, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.74))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, width * 0.14)
                    .padding(.top, width * 0.1)
            }
            Capsule().fill(.white.opacity(0.45))
                .frame(width: max(1, width * 0.016))
                .padding(.vertical, width * 0.12)
                .offset(x: -width * 0.43)
            shape.strokeBorder(.white.opacity(0.93), lineWidth: max(0.6, width * 0.009))
            shape.inset(by: width * 0.023)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.75), .clear, tone.edge.opacity(0.75)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing),
                              lineWidth: width * 0.018)
        }
        .clipShape(shape)
    }
}

// 仅传递可见封面的几何位置，转场层不持有金额或旧快照。
struct CoverPositions: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, updated in updated })
    }
}

// 在同一张系统弹层内从原位置拿起封面。业务状态由账本管理处理。
struct CoverLift: View {
    let symbol: String
    let origin: CGRect
    let size: CGSize
    let onOpened: () -> Void
    @State private var lifted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = min(size.width * 0.48, size.height * 0.52)
        ZStack {
            LedgerStyle.paper.opacity(lifted ? 1 : 0)
            BookCover(symbol: symbol, opening: lifted ? 1 : 0)
                .frame(width: lifted ? width : origin.width)
                .position(x: lifted ? size.width * 0.68 : origin.midX,
                          y: lifted ? size.height * 0.42 : origin.midY)
        }
        .onAppear {
            withAnimation(LedgerMotion.openBook.animation(reduceMotion: reduceMotion)) {
                lifted = true
            } completion: {
                onOpened()
            }
        }
    }
}
