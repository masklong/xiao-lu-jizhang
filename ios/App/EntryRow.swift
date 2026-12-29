import SwiftUI

// 编辑和展开备注是两个独立操作。短备注只读，长备注才提供展开入口。
struct EntryRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    let entry: Entry
    let account: String?
    let hidden: Bool
    let edit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: edit) {
                HStack(spacing: 12) {
                    CategoryIcon(category: entry.category)
                    let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    layout {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.category).font(.body.weight(.semibold))
                                .contentTransition(.opacity)
                            Text([entry.author, account].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                                .accessibilityLabel("记账人 " + (entry.author ?? "") + (account.map { "，账户 " + $0 } ?? ""))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        let sign = entry.expense ? "−" : "+"
                        Text(hidden ? sign + "••••" : sign + LedgerMoney.display(Decimal(entry.amount)))
                            .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
                            .foregroundStyle(entry.expense ? LedgerStyle.ink : LedgerStyle.accent)
                            .lineLimit(1).minimumScaleFactor(0.6).layoutPriority(1)
                            .contentTransition(hidden || reduceMotion ? .identity : .numericText(value: signedAmount))
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .accessibilityIdentifier("entry." + entry.id)
            if !entry.note.isEmpty {
                ViewThatFits(in: .horizontal) {
                    if !entry.note.contains("\n") {
                        note.fixedSize().padding(.top, 5)
                    }
                    Button {
                        // 行高和文字行数一起变化，滚动和编辑其它流水不触发该事务。
                        withAnimation(LedgerMotion.reveal.animation(reduceMotion: reduceMotion)) { expanded.toggle() }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            note.lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            LedgerChevron(expanded: expanded).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    .accessibilityIdentifier("entryNote." + entry.id)
                }
                .padding(.leading, typeSize.isAccessibilitySize ? 0 : 54)
                .font(.subheadline).foregroundStyle(LedgerStyle.secondary)
            }
        }
        // 流水行保留列表原生的触摸和侧滑反馈。仅更新同一条记录时过渡，不给滚动中出现的行注册多组动画。
        .buttonStyle(.plain)
        .animation(LedgerMotion.change.animation(reduceMotion: reduceMotion || hidden), value: entry.revision)
        .padding(.vertical, 6)
        .onChange(of: entry.note) { _, _ in expanded = false }
    }

    private var signedAmount: Double { Double(entry.expense ? -entry.amount : entry.amount) }

    private var note: some View {
        Text("备注　" + entry.note).multilineTextAlignment(.leading)
    }
}
