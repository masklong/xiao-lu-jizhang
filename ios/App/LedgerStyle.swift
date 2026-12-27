import SwiftUI

// 首页、编辑和家庭设置共用的颜色。蜂蜜黄和深绿始终成对使用。
enum LedgerStyle {
    static let paper = adaptive(0xFAF8F1, 0x141D1B)
    static let surface = adaptive(0xFFFFFF, 0x202C28)
    static let ink = adaptive(0x183C32, 0xECF6ED)
    static let accent = adaptive(0x146646, 0x91DEC0)
    static let forest = color(0x143F33)
    static let honey = color(0xFFD654)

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
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(selected ? LedgerStyle.forest : style.color)
            .frame(width: 42, height: 42)
            .background(selected ? LedgerStyle.honey : style.color.opacity(0.13), in: Circle())
            .accessibilityHidden(true)
    }
}
