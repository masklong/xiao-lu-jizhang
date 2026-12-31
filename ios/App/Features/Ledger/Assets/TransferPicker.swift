import SwiftUI

// 只在账户超过首屏容量时提供搜索，关闭浮层即丢弃查询条件。
struct TransferPicker: View {
    let side: TransferSide
    let accounts: [LedgerAccount]
    let balances: [String: Decimal]
    let current: String?
    let opposite: String?
    let space: Namespace.ID
    let cancel: () -> Void
    let choose: (LedgerAccount, CGPoint?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    @State private var query = ""
    @AccessibilityFocusState private var focused: Bool

    private static let searchThreshold = 5

    static func idealHeight(count: Int) -> CGFloat {
        let header: CGFloat = count > searchThreshold ? 122 : 78
        return header + CGFloat(min(count, 6)) * 60
    }

    private var matches: [LedgerAccount] {
        let term = query.trimmed
        if term.isEmpty { return accounts }
        return accounts.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("选择" + side.title).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focused)
                Spacer()
                Button(action: cancel) {
                    Label("关闭", systemImage: "xmark")
                        .labelStyle(.iconOnly).font(.subheadline.bold())
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .ledgerPress()
                .accessibilityIdentifier("movement.closePicker")
            }
            .padding(.leading, 10)
            ScrollView {
                LazyVStack(spacing: 4) {
                    if accounts.count > Self.searchThreshold {
                        HStack {
                            Image(systemName: "magnifyingglass").accessibilityHidden(true)
                            TextField("搜索账户", text: $query)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .accessibilityIdentifier("movement.search")
                            if !query.isEmpty {
                                Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
                            }
                        }
                        .padding(.leading, 12)
                        .frame(minHeight: 44)
                        .background(LedgerStyle.track.opacity(0.3), in: RoundedRectangle(cornerRadius: 14))
                    }
                    let results = matches
                    if results.isEmpty {
                        Text("没有匹配的账户").font(.subheadline).padding(.vertical, 18)
                    }
                    ForEach(results) { account in
                        TransferOption(account: account, balance: balances[account.id], selected: account.id == current,
                                       swaps: account.id == opposite, space: space, choose: choose)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(10)
        .opacity(revealed || reduceMotion ? 1 : 0)
        .background { LedgerGlass(shape: RoundedRectangle(cornerRadius: 26, style: .continuous)) }
        .accessibilityAction(.escape, cancel)
        .onAppear {
            focused = true
            // 只让文字稍晚于玻璃出现，点击和选择无需等待动画。
            withAnimation(LedgerMotion.feedback.animation(reduceMotion: reduceMotion)?.delay(0.10)) {
                revealed = true
            }
        }
    }
}

private struct TransferOption: View {
    let account: LedgerAccount
    let balance: Decimal?
    let selected: Bool
    let swaps: Bool
    let space: Namespace.ID
    let choose: (LedgerAccount, CGPoint?) -> Void
    @State private var origin: CGPoint?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button { choose(account, origin) } label: {
            HStack(spacing: 8) {
                AssetKindIcon(kind: account.kind)
                    .scaleEffect(0.86)
                    .onGeometryChange(for: CGPoint.self) { proxy in
                        let frame = proxy.frame(in: .named(space))
                        return CGPoint(x: frame.midX, y: frame.midY)
                    } action: { origin = $0 }
                let layout = typeSize.ledgerRow(spacing: 6)
                layout {
                    Text(account.name).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if let balance {
                        AssetAmount(balance: balance, hidden: false, font: .footnote)
                            .foregroundStyle(LedgerStyle.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if selected {
                        Image(systemName: "checkmark").accessibilityHidden(true)
                    } else if swaps {
                        Image(systemName: "arrow.left.arrow.right").accessibilityHidden(true)
                    } else {
                        Color.clear
                    }
                }
                .font(.footnote.bold()).frame(width: 20, height: 20)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(LedgerStyle.surface.opacity(selected ? 0.8 : 0), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityIdentifier("movement.choose." + account.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(swaps ? "互换转出与转入账户" : "")
    }
}
