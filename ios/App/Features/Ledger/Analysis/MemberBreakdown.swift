import SwiftUI

// 统计原记账人。旧服务只能按昵称分组，同名不猜测身份，已退出成员保持匿名。
struct MemberContribution: Identifiable {
    let id: String
    let title: String
    let count: Int
    let amount: Decimal
    let share: Decimal

    static func key(_ entry: Entry) -> String {
        entry.memberId ?? "name:" + (entry.author ?? "未知")
    }

    static func summarize(_ report: AnalysisReport) -> [Self] {
        let groups = Dictionary(grouping: report.entries, by: key)
        let names = groups.compactMapValues { $0.first?.author }
        let frequency = Dictionary(grouping: names.values, by: { $0 }).mapValues(\.count)
        return groups.map { key, entries in
            var title = names[key] ?? "未知"
            if frequency[title, default: 0] > 1, let member = entries.first?.memberId {
                title += " · " + member.suffix(6)
            }
            let amount = entries.reduce(Decimal.zero) { $0 + Decimal($1.amount) }
            return Self(id: key, title: title, count: entries.count, amount: amount, share: amount / report.total)
        }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }

    var color: Color { LedgerCategory.appearance(id).color }
}

struct MemberBreakdown: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    let report: AnalysisReport
    let proxy: ScrollViewProxy
    let inspect: (MemberContribution) -> Void

    var body: some View {
        let groups = MemberContribution.summarize(report)
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("成员支出").font(.headline)
                        Text(groups.contains { $0.id.hasPrefix("name:") } ? "缺少身份的记录按昵称归组" : "按记账人统计")
                            .font(.caption).foregroundStyle(LedgerStyle.secondary)
                    }
                    Spacer()
                    HStack(spacing: -8) {
                        ForEach(groups.prefix(4)) { group in
                            avatar(group)
                        }
                    }.accessibilityHidden(true)
                    LedgerChevron(expanded: expanded).font(.caption.bold())
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .ledgerPress().accessibilityIdentifier("analysis.members")
            if !hidden && !typeSize.isAccessibilitySize {
                let items = groups.prefix(LiquidItem.visibleLimit).map {
                    LiquidItem(id: $0.id, name: $0.title, amount: $0.amount, tint: $0.color, initials: String($0.title.prefix(1)))
                }
                LiquidCluster(items: items, expanded: expanded, fromParent: true) { id in
                    if let group = groups.first(where: { $0.id == id }) { inspect(group) }
                }
            }
            if expanded {
                ForEach(groups) { group in
                    Button { inspect(group) } label: {
                        HStack {
                            avatar(group)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.title).font(.subheadline.weight(.medium))
                                Text("\(group.count) 笔").font(.caption)
                            }
                            Spacer()
                            if !hidden {
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(LedgerMoney.display(group.amount)).font(.subheadline.monospacedDigit())
                                    Text(group.share, format: .percent.precision(.fractionLength(0...1)))
                                        .font(.caption).foregroundStyle(LedgerStyle.secondary)
                                }
                            }
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .ledgerPress().accessibilityIdentifier("analysis.member." + group.id)
                }
            }
        }
        .padding(16).ledgerPanel()
        .id("members.header")
        .onChange(of: expanded) { _, open in
            if open {
                withAnimation(LedgerMotion.liquid.animation(reduceMotion: reduced)) {
                    proxy.scrollTo("members.header", anchor: .top)
                }
            }
        }
        .ledgerMotion(.liquid, value: expanded)
        .transaction(value: hidden) { $0.animation = nil; $0.disablesAnimations = true }
    }

    private func avatar(_ group: MemberContribution) -> some View {
        Text(String(group.title.prefix(1))).font(.subheadline.bold()).foregroundStyle(group.color)
            .frame(width: 34, height: 34).ledgerDisc(tone: group.color)
    }
}
