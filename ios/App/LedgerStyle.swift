import SwiftUI

// 账本沿用小鹿图标的墨绿、奶油色和暖黄。黄色上的文字固定用深绿。
enum LedgerStyle {
    static let paper = adaptive(0xF6F7F3, 0x101713)
    static let surface = adaptive(0xFFFFFF, 0x1B2720)
    static let ink = adaptive(0x172D23, 0xF3F7F1)
    static let secondary = adaptive(0x596960, 0xB6C7BC)
    static let accent = adaptive(0x11613E, 0x94E1B2)
    static let onAccent = adaptive(0xFFFFFF, 0x0B3625)
    static let action = color(0x104D33)
    static let forest = color(0x0B3926)
    static let honey = color(0xFFD440)
    static let sky = adaptive(0xE8EFE7, 0x2A3B30)

    // 小面积图标和图表共用同一套色相，浅色背景上压低亮度以保留轮廓。
    static let tangerine = adaptive(0xBB5416, 0xFFAB71)
    static let berry = adaptive(0xBA4667, 0xFD9BB4)
    static let lake = adaptive(0x316AA6, 0x88BFFF)
    static let violet = adaptive(0x6952AA, 0xBFA9FF)
    static let teal = adaptive(0x167975, 0x84D8CA)
    static let chestnut = adaptive(0x86592E, 0xE2B181)
    static let coral = adaptive(0xBA3832, 0xFF9991)

    private static func color(_ hex: Int) -> Color {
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
                .font(font.monospacedDigit()).ledgerNumber(amount).accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// 账户列表、编辑和资产分析共用同一套类型展示。
enum AssetKind {
    static func appearance(_ kind: String) -> (title: String, symbol: String, color: Color) {
        switch kind {
        case "cash": return ("现金", "banknote.fill", LedgerStyle.accent)
        case "bank": return ("储蓄卡", "building.columns.fill", LedgerStyle.lake)
        case "wallet": return ("电子钱包", "wallet.pass.fill", LedgerStyle.tangerine)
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
        switch category {
        case "餐饮": return ("fork.knife", LedgerStyle.tangerine)
        case "购物": return ("bag.fill", LedgerStyle.berry)
        case "交通": return ("car.fill", LedgerStyle.lake)
        case "居家": return ("house.fill", LedgerStyle.accent)
        case "育儿": return ("teddybear.fill", LedgerStyle.chestnut)
        case "医疗": return ("cross.case.fill", LedgerStyle.coral)
        case "娱乐": return ("gamecontroller.fill", LedgerStyle.violet)
        case "工资": return ("banknote.fill", LedgerStyle.accent)
        case "奖金": return ("medal.fill", LedgerStyle.tangerine)
        case "红包": return ("gift.fill", LedgerStyle.coral)
        default: return ("square.grid.2x2.fill", LedgerStyle.secondary)
        }
    }
}

struct CategoryIcon: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let category: String
    var selected = false

    var body: some View {
        let style = LedgerCategory.appearance(category)
        let foreground = contrast == .increased ? LedgerStyle.ink : style.color
        Image(systemName: style.symbol)
            .contentTransition(.opacity)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(selected ? LedgerStyle.forest : foreground)
            .frame(width: 42, height: 42)
            .background(selected ? LedgerStyle.honey : style.color.opacity(0.11), in: Circle())
            .accessibilityHidden(true)
    }
}
