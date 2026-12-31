import SwiftUI

// 一级占比以本期总额为分母。展开后独立呈现组内占比，明细入口和展开按钮各司其职。
struct CategoryBreakdown: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var expanded: String?
    let report: AnalysisReport
    let expense: Bool
    let proxy: ScrollViewProxy
    @Environment(\.accessibilityReduceMotion) private var reduced
    let inspect: (String, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(expense ? "支出去向" : "收入来源").font(.headline)
                Spacer()
                Text("\(report.categories.count) 类 · \(report.entries.count) 笔")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
            if report.categories.count > 1 {
                CategoryDistribution(categories: report.categories, expense: expense)
                    .padding(.vertical, 4)
            }
            let parents = Set((store.workspace?.catalog ?? []).filter { $0.scope == "expense" && $0.parts.count == 2 }
                .map { ExpensePath($0.path).root })
            ForEach(report.categories) { group in
                let expandable = expense && (!group.children.isEmpty || parents.contains(group.id))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        groupRow(group)
                        if expandable { disclosure(group) }
                    }
                    if expandable, !hidden, !typeSize.isAccessibilitySize, group.children.count > 1 {
                        let items = group.children.prefix(LiquidItem.visibleLimit).map {
                            LiquidItem(id: $0.id, name: ExpensePath($0.id).child ?? "未细分", amount: $0.amount)
                        }
                        LiquidCluster(items: items, expanded: expanded == group.id, fromParent: true) { inspect($0, true) }
                            .transaction(value: hidden) { $0.animation = nil }
                    }
                    if expandable && expanded == group.id {
                        children(group).transition(.ledgerReveal)
                    }
                }
                .id("group." + group.id)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("stats.\(expense ? "expense" : "income").\(group.id)")
                .ledgerMotion(.liquid, value: expanded == group.id)
            }
        }
        .padding(16)
        .ledgerPanel()
        .onChange(of: expanded) { _, path in
            // 靠近底部的分类展开时，让新分出的子项进入可视区域。
            if let path {
                withAnimation(LedgerMotion.liquid.animation(reduceMotion: reduced)) {
                    proxy.scrollTo("group." + path, anchor: .top)
                }
            }
        }
        .onChange(of: report.categories.map(\.id)) { _, ids in
            if let expanded, !ids.contains(expanded) { self.expanded = nil }
        }
    }

    private func groupRow(_ group: CategoryTotal) -> some View {
        Button { inspect(group.id, false) } label: {
            HStack(spacing: 10) {
                CategoryIcon(category: group.id, expense: expense)
                VStack(alignment: .leading, spacing: 6) {
                    let row = typeSize.ledgerRow(spacing: 5)
                    row {
                        Text(group.id).font(.headline)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 2) }
                        Text(LedgerMoney.display(group.amount))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .ledgerNumber(group.amount)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text("\(group.count) 笔")
                        Text("占本期 " + group.shareText)
                    }
                    .font(.caption).foregroundStyle(LedgerStyle.secondary)
                    ProgressView(value: NSDecimalNumber(decimal: group.share).doubleValue)
                        .tint(LedgerCategory.appearance(group.id).color)
                        .ledgerMotion(value: group.share)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityHint("查看本分类全部明细")
        .accessibilityIdentifier("analysis.category." + group.id)
    }

    private func disclosure(_ group: CategoryTotal) -> some View {
        let open = expanded == group.id
        return Button { expanded = open ? nil : group.id } label: {
            VStack(spacing: 3) {
                LedgerChevron(expanded: open)
                    .font(.footnote.bold())
                    .frame(width: 26, height: 26)
                    .ledgerDisc(tone: LedgerCategory.appearance(group.id).color)
                Text(open ? "收起" : "细分").font(.caption2.weight(.medium))
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityLabel((open ? "收起" : "展开") + group.id + "构成")
        .accessibilityIdentifier("analysis.expand." + group.id)
    }

    private func children(_ group: CategoryTotal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("占「" + group.id + "」支出").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(group.children.isEmpty ? [group] : group.children) { child in
                let direct = child.id == group.id
                Button { inspect(child.id, true) } label: {
                    HStack(spacing: 8) {
                        CategoryIcon(category: child.id)
                        let row = typeSize.ledgerRow(spacing: 4)
                        row {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ExpensePath(child.id).child ?? "未细分").font(.subheadline.weight(.semibold))
                                Text("\(child.count) 笔 · " + (group.children.isEmpty ? "100%" : child.shareText))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                            Text(LedgerMoney.display(child.amount))
                                .font(.footnote.monospacedDigit().weight(.semibold))
                                .ledgerNumber(child.amount)
                        }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .ledgerPress()
                .accessibilityIdentifier((direct ? "analysis.direct." : "analysis.child.") + child.id)
            }
        }
        .padding(12)
        .background(LedgerStyle.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
