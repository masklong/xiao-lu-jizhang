import SwiftUI

// 背景与主操作采用雾白、炭黑。亮珊瑚只用于图形，小字另用高对比色。
enum LedgerStyle {
    static let paper = adaptive(0xF2F2F6, 0x101014)
    static let surface = adaptive(0xFFFFFF, 0x212127)
    static let ink = adaptive(0x0B0B0D, 0xF8F8FA)
    static let secondary = adaptive(0x606067, 0xBCBCC6)
    static let accent = adaptive(0x1D1D1D, 0xF4F4F8)
    static let onAccent = adaptive(0xFFFFFF, 0x131317)
    static let well = adaptive(0xE8E8EE, 0x313139)
    static let track = adaptive(0xCECED2, 0x53535E)
    static let signal = adaptive(0xF84E39, 0xFF7865)
    static let rim = adaptive(0xFFFFFF, 0x55555F)
    static let shadow = adaptive(0x30304E, 0x000000)

    // 分类、账户及图表共享色相，独立于封套的装饰色。
    static let tangerine = adaptive(0xAC4C16, 0xFFAF77)
    static let berry = adaptive(0xB13763, 0xFF9ABD)
    static let lake = adaptive(0x285DA6, 0x92BEFF)
    static let violet = adaptive(0x6F40A5, 0xD5A9FF)
    static let teal = adaptive(0x086C68, 0x80DFD1)
    static let mint = adaptive(0x207044, 0x83DFA6)
    static let chestnut = adaptive(0x81552E, 0xE8BD8A)
    static let coral = adaptive(0xB63224, 0xFF9483)

    static func color(_ hex: Int) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
              green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(color(traits.userInterfaceStyle == .dark ? dark : light))
        })
    }
}

extension DynamicTypeSize {
    // 辅助字号统一改为左对齐纵排，保留水平布局各自的间距和基线。
    func ledgerRow(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) -> AnyLayout {
        if isAccessibilitySize { return AnyLayout(VStackLayout(alignment: .leading)) }
        return AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
    }
}

// 金额按分传入，隐藏资产时仅提供占位内容，辅助功能也不朗读真实金额。
struct LedgerMetric: View {
    let title: String
    let amount: Decimal?
    let id: String
    var font: Font = .system(.title3, design: .rounded, weight: .semibold)
    var spacing: CGFloat = 6
    var opacity: Double = 0.76

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(title).font(.subheadline).foregroundStyle(LedgerStyle.ink.opacity(opacity))
                .ledgerReplacement(title)
            Text(amount.map(LedgerMoney.display) ?? "••••••")
                .font(font.monospacedDigit()).ledgerNumber(amount)
                .accessibilityLabel(amount.map(LedgerMoney.display) ?? "金额已隐藏")
                .accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// 实心勾选不依赖符号调色板的图层顺序。增强对比时使用与主操作相同的黑白色对。
struct LedgerSelectionMark: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .heavy))
            .foregroundStyle(LedgerStyle.onAccent)
            .frame(width: 16, height: 16)
            .background(contrast == .increased ? LedgerStyle.accent : LedgerStyle.signal, in: Circle())
            .overlay(Circle().strokeBorder(LedgerStyle.onAccent, lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// 账户列表、编辑和资产分析共用同一套类型展示。
enum AssetKind {
    static func appearance(_ kind: String) -> (title: String, symbol: String, color: Color) {
        switch kind {
        case "cash": return ("现金", "banknote.fill", LedgerStyle.mint)
        case "bank": return ("储蓄卡", "building.columns.fill", LedgerStyle.lake)
        case "wallet": return ("电子钱包", "wallet.pass.fill", LedgerStyle.tangerine)
        case "wechat": return ("微信", "bubble.left.and.bubble.right.fill", LedgerStyle.mint)
        case "alipay": return ("支付宝", "qrcode", LedgerStyle.lake)
        case let custom where custom.hasPrefix("custom:"):
            return (String(custom.dropFirst(7)), "wallet.pass.fill", LedgerStyle.teal)
        case "investment": return ("投资理财", "chart.line.uptrend.xyaxis", LedgerStyle.violet)
        case "receivable": return ("应收款", "person.crop.circle.badge.plus", LedgerStyle.teal)
        case "credit": return ("信用卡", "creditcard.fill", LedgerStyle.violet)
        case "loan": return ("贷款", "calendar.badge.clock", LedgerStyle.berry)
        default: return ("其他", "tray.fill", LedgerStyle.secondary)
        }
    }

    static func isCredit(_ kind: String) -> Bool {
        kind == "credit" || kind == "loan"
    }
}

// 分类在明细、统计与编辑器中保持相同语义，旧分类也能原样编辑。
enum LedgerCategory {
    static let expenses = ["餐饮", "购物", "交通", "居家", "育儿", "医疗", "娱乐", "其他"]
    static let income = ["工资", "奖金", "红包", "其他"]

    static func appearance(_ category: String) -> (symbol: String, color: Color) {
        let root = ExpensePath(category).root
        switch root {
        case "餐饮": return ("fork.knife", LedgerStyle.tangerine)
        case "购物": return ("bag.fill", LedgerStyle.berry)
        case "交通": return ("car.fill", LedgerStyle.lake)
        case "居家": return ("house.fill", LedgerStyle.mint)
        case "育儿": return ("teddybear.fill", LedgerStyle.chestnut)
        case "医疗": return ("cross.case.fill", LedgerStyle.coral)
        case "娱乐": return ("gamecontroller.fill", LedgerStyle.violet)
        case "工资": return ("banknote.fill", LedgerStyle.mint)
        case "奖金": return ("medal.fill", LedgerStyle.tangerine)
        case "红包": return ("gift.fill", LedgerStyle.coral)
        case "其他": return ("square.grid.2x2.fill", LedgerStyle.secondary)
        default:
            // 自定义分类在环图、排行和不同设备上保持同色，二级沿用一级色。
            let colors = [LedgerStyle.teal, LedgerStyle.tangerine, LedgerStyle.berry, LedgerStyle.lake,
                          LedgerStyle.violet, LedgerStyle.mint, LedgerStyle.chestnut]
            let index = root.precomposedStringWithCanonicalMapping.utf8.reduce(0) { ($0 * 31 + Int($1)) % colors.count }
            return ("square.grid.2x2.fill", colors[index])
        }
    }
}

struct CategoryIcon: View {
    @EnvironmentObject private var store: Store
    @Environment(\.colorSchemeContrast) private var contrast
    let category: String
    var expense = true
    var selected = false

    var body: some View {
        let style = LedgerCategory.appearance(category)
        let foreground = contrast == .increased ? LedgerStyle.ink : style.color
        let icons = store.workspace?.catalogIcons?[expense ? "expense" : "income"]
        let artwork = icons?[category] ?? icons?[ExpensePath(category).root]
        CatalogMark(artwork: artwork, fallback: style.symbol)
            .contentTransition(.opacity)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(selected ? LedgerStyle.onAccent : foreground)
            .frame(width: 42, height: 42)
            .ledgerDisc(tone: style.color, selected: selected)
            .accessibilityHidden(true)
    }
}
