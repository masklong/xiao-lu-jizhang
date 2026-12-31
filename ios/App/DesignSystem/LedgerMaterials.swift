import SwiftUI

// 封套使用同色的透光面和深色边缘。文字和控件始终单独绘制在材质上方。
enum LedgerTone: CaseIterable {
    case blue, honey, peach, ice, mint, lilac

    private var colors: (face: Int, edge: Int) {
        switch self {
        case .blue: return (0x99BFF4, 0x397CEB)
        case .honey: return (0xFDD7A0, 0xF49924)
        case .peach: return (0xFEC2A9, 0xF86E3A)
        case .ice: return (0x91E0F9, 0x10ADD8)
        case .mint: return (0xBAEEC4, 0x3BB974)
        case .lilac: return (0xE7CDF6, 0xB066E4)
        }
    }

    var face: Color { LedgerStyle.color(colors.face) }
    var edge: Color { LedgerStyle.color(colors.edge) }
}

// 光从左上方落下。仅让承载面投影，避免文字或图表边缘出现重影。
struct LedgerPaper: View {
    var tone: LedgerTone?
    var radius: CGFloat = 24
    var strength: Double = 0.35
    // 分组列表按单元格裁切，边到边的封面只保留内部倒角。
    var raised = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let intensity = scheme == .dark ? strength * 0.38 : strength
        let wash = tone?.face ?? LedgerStyle.surface
        let edge = tone?.edge ?? LedgerStyle.well
        let shade = LedgerStyle.shadow.opacity(tone == nil ? 0.045 : 0.11)
        shape.fill(LedgerStyle.surface)
            .overlay {
                shape.fill(LinearGradient(colors: [
                    wash.opacity(intensity * 0.28), wash.opacity(intensity), edge.opacity(intensity * 0.65)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.strokeBorder(LedgerStyle.rim.opacity(0.8), lineWidth: 1)
                shape.strokeBorder(ledgerBevel, lineWidth: tone == nil ? 0.5 : 2).padding(1)
                if contrast == .increased {
                    shape.strokeBorder(LedgerStyle.secondary, lineWidth: 1)
                }
            }
            .shadow(color: raised ? shade : .clear,
                    radius: tone == nil ? 7 : 12, y: tone == nil ? 3 : 7)
            .allowsHitTesting(false)
    }
}

private var ledgerBevel: LinearGradient {
    LinearGradient(colors: [LedgerStyle.rim, .clear, LedgerStyle.shadow.opacity(0.09)],
                   startPoint: .topLeading, endPoint: .bottomTrailing)
}

// 悬浮控件采样实际滚过的内容。辅助显示模式下用实色保持图标对比度。
struct LedgerGlass<S: InsettableShape>: View {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if opaque || contrast == .increased {
                shape.fill(LedgerStyle.surface)
            } else {
                shape.fill(.thinMaterial)
                    .overlay(shape.fill(LedgerStyle.surface.opacity(0.22)))
            }
        }
        .overlay(shape.strokeBorder(contrast == .increased ? LedgerStyle.secondary : LedgerStyle.rim.opacity(0.86),
                                    lineWidth: 0.8))
        .shadow(color: LedgerStyle.shadow.opacity(0.13), radius: 10, y: 5)
        .allowsHitTesting(false)
    }
}

struct LedgerKey<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape.fill(LinearGradient(colors: [LedgerStyle.accent, LedgerStyle.ink],
                                  startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(ledgerBevel, lineWidth: 0.65))
            .shadow(color: LedgerStyle.shadow.opacity(0.19), radius: 7, y: 4)
            .allowsHitTesting(false)
    }
}

extension View {
    // 小尺寸图标采用固定底色，避免列表滚动时逐行采样后景。
    func ledgerDisc(tone: Color = .clear, selected: Bool = false) -> some View {
        background {
            if selected {
                LedgerKey(shape: Circle())
            } else {
                Circle().fill(LedgerStyle.surface)
                    .overlay(Circle().fill(tone.opacity(0.13)))
                    .overlay(Circle().strokeBorder(ledgerBevel, lineWidth: 1))
                    .shadow(color: LedgerStyle.shadow.opacity(0.09), radius: 4, y: 2)
            }
        }
    }

    func ledgerRail() -> some View {
        background {
            Capsule().fill(LedgerStyle.well)
                .overlay(Capsule().strokeBorder(LedgerStyle.track.opacity(0.65), lineWidth: 1))
        }
    }

    func ledgerChoice(_ selected: Bool) -> some View {
        foregroundStyle(selected ? LedgerStyle.onAccent : LedgerStyle.ink)
            .background {
                if selected {
                    LedgerKey(shape: Capsule())
                } else {
                    LedgerPaper(radius: 22)
                }
            }
    }

    // 只定制系统弹层的外观。高度、关闭权限与草稿处理仍归调用方。
    func ledgerSheet() -> some View {
        presentationCornerRadius(32)
            .presentationBackground(LedgerStyle.paper)
            .presentationDragIndicator(.visible)
            .tint(LedgerStyle.accent)
    }
}
