import SwiftUI

// 以 48 点为基准绘制双面圆牌，消息角标由底栏独立承载。
struct LedgerAssistantIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var beat = 0

    private struct Pose {
        var eyes = 1.0
        var angle = 0.0
    }

    var body: some View {
        let animate = !reduceMotion && phase == .active
        GeometryReader { proxy in
            Group {
                if animate {
                    animatedDisc
                } else {
                    disc(Pose())
                }
            }
            .frame(width: 48, height: 48)
            .scaleEffect(proxy.size.width / 48, anchor: .topLeading)
        }
        .accessibilityHidden(true)
    }

    // 两次眨眼之间只在需要时更新画面。离开前台、隐藏底栏或减少动态效果时停止。
    private var animatedDisc: some View {
        Color.clear.frame(width: 48, height: 48)
            .keyframeAnimator(initialValue: Pose(), trigger: beat) { _, pose in
                disc(pose)
            } keyframes: { _ in
                KeyframeTrack(\.eyes) {
                    CubicKeyframe(0.06, duration: 0.09)
                    CubicKeyframe(1, duration: 0.11)
                }
                KeyframeTrack(\.angle) {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: 0.85)
                    CubicKeyframe(beat.isMultiple(of: 2) ? 4 * .pi : 0, duration: 0.86,
                                  startVelocity: 0, endVelocity: 0)
                }
            }
            .task {
                do {
                    try await Task.sleep(for: .seconds(1.2))
                    while !Task.isCancelled {
                        beat += 1
                        try await Task.sleep(for: .seconds(3.2))
                    }
                } catch { return }
            }
    }

    nonisolated private func disc(_ pose: Pose) -> some View {
        let facing = cos(pose.angle)
        let gold = facing < 0
        let depth = sin(pose.angle) * 2.6
        let edge = LedgerStyle.color(gold ? 0xD99303 : 0x373D47)
        return ZStack {
            // 侧面由两端的椭圆和中间的直边组成，转到正侧面时仍有厚度。
            Rectangle().fill(edge).frame(width: abs(depth) * 2)
            Circle().fill(edge).scaleEffect(x: abs(facing)).offset(x: depth)
            Group {
                if gold {
                    Circle().fill(LedgerStyle.color(0xFFD11A))
                        .overlay(Circle().strokeBorder(LedgerStyle.color(0xE7A400), lineWidth: 1.8).padding(4))
                        .overlay {
                            Image(systemName: "dollarsign")
                                .font(.system(size: 26, weight: .heavy, design: .rounded))
                                .foregroundStyle(LedgerStyle.color(0x975700))
                        }
                } else {
                    Circle().fill(LedgerStyle.color(0x0C0D0F))
                        .overlay {
                            HStack(spacing: 2.6) {
                                eye
                                eye
                            }
                            .scaleEffect(y: pose.eyes)
                            .offset(y: -2)
                        }
                }
            }
            .scaleEffect(x: abs(facing))
            .offset(x: -depth)
        }
        .frame(width: 48, height: 48)
    }

    nonisolated private var eye: some View {
        Ellipse().fill(.white).frame(width: 11.5, height: 15)
            .overlay {
                Ellipse().fill(.black).frame(width: 4.7, height: 6.2).offset(x: -2.1)
            }
    }
}
