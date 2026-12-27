import SwiftUI

// 颜色按日夜成对管理。正文与操作按钮分别控制亮度，避免浅色玻璃上的文字失去对比度。
enum LedgerStyle {
    static let paper = adaptive(0xEDF5FB, 0x08131C)
    static let surface = adaptive(0xFFFFFF, 0x172832)
    static let ink = adaptive(0x102E39, 0xF0FAFF)
    static let accent = adaptive(0x006D6A, 0x72EEE2)
    static let action = color(0x007D78)
    static let forest = color(0x103C3C)
    static let honey = color(0xFFE275)
    static let sea = adaptive(0xB6F2E4, 0x124A50)
    static let sky = adaptive(0xC2E6FF, 0x162F49)
    static let lagoon = adaptive(0x69CADD, 0x116385)
    static let sunlight = adaptive(0xFFEBAD, 0x494332)
    static let rim = adaptive(0xFFFFFF, 0xBBEEFF).opacity(0.40)
    static let shadow = adaptive(0x184855, 0x000000).opacity(0.075)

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

// 分类在明细、统计与编辑器中保持相同语义，旧分类也能原样编辑。
enum LedgerCategory {
    static let expenses = ["餐饮", "购物", "交通", "居家", "育儿", "医疗", "娱乐", "其他"]
    static let income = ["工资", "奖金", "红包", "其他"]

    static func appearance(_ category: String) -> (symbol: String, color: Color) {
        switch category {
        case "餐饮": return ("fork.knife", .orange)
        case "购物": return ("bag.fill", .pink)
        case "交通": return ("car.fill", .blue)
        case "居家": return ("house.fill", .teal)
        case "育儿": return ("teddybear.fill", .purple)
        case "医疗": return ("cross.case.fill", .red)
        case "娱乐": return ("gamecontroller.fill", .indigo)
        case "工资": return ("banknote.fill", .green)
        case "奖金": return ("medal.fill", .orange)
        case "红包": return ("gift.fill", .red)
        default: return ("square.grid.2x2.fill", .gray)
        }
    }
}

struct CategoryIcon: View {
    let category: String
    var selected = false

    var body: some View {
        let style = LedgerCategory.appearance(category)
        Image(systemName: style.symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(selected ? LedgerStyle.forest : style.color)
            .frame(width: 42, height: 42)
            .background {
                let pigment = selected ? LedgerStyle.honey : style.color
                Circle().fill(LinearGradient(colors: [pigment.opacity(selected ? 0.76 : 0.1),
                                                     pigment.opacity(selected ? 1 : 0.22)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().strokeBorder(pigment.opacity(0.20), lineWidth: 0.7))
            }
            .accessibilityHidden(true)
    }
}
