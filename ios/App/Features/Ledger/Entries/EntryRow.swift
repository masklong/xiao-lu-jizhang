import SwiftUI

// List 的实际可滚动高度可能比行内详情的布局晚一轮更新。每个列表只保留最后一次展开请求。
struct EntryListReader<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pending: String?
    let content: (EntryListProxy) -> Content

    var body: some View {
        ScrollViewReader { reader in
            let proxy = EntryListProxy(reader: reader, pending: $pending, reduced: reduced)
            if #available(iOS 18, *) {
                content(proxy)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { old, new in
                        if new > old, let pending { proxy.reveal(pending) }
                    }
            } else {
                content(proxy)
            }
        }
    }
}

@MainActor
struct EntryListProxy {
    let reader: ScrollViewProxy
    @Binding var pending: String?
    let reduced: Bool

    func cancel(_ id: String) {
        if pending == id { pending = nil }
    }

    func reveal(_ id: String) {
        guard pending == id else { return }
        pending = nil
        withAnimation(LedgerMotion.change.animation(reduceMotion: reduced)) {
            reader.scrollTo(id, anchor: .top)
        }
    }
}

// 编辑和展开备注是两个独立操作。短备注只读，长备注才提供展开入口。
struct EntryRow: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    let entry: Entry
    let account: String?
    let hidden: Bool
    var category: String?
    var exact = false
    var detailPrefix = "entry."
    let list: EntryListProxy
    var onExpand: () -> Void = {}
    let edit: () -> Void
    @State private var showingParts = false
    @State private var awaitingLayout = false

    private var amount: Int { entry.share(in: category, exact: exact) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button(action: store.canEdit(entry) ? edit : toggleDetail) {
                    HStack(spacing: 12) {
                        CategoryIcon(category: category ?? entry.category, expense: entry.expense)
                        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                        layout {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(category ?? entry.categoryTitle).font(.body.weight(.semibold))
                                    .contentTransition(.opacity)
                                Text([entry.author, account].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                                    .accessibilityLabel("记账人 " + (entry.author ?? "") + (account.map { "，账户 " + $0 } ?? ""))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            let sign = entry.expense ? "−" : "+"
                            Text(hidden ? sign + "••••" : sign + LedgerMoney.display(Decimal(amount)))
                                .accessibilityLabel((entry.expense ? "支出，" : "收入，") +
                                                    (hidden ? "金额已隐藏" : LedgerMoney.display(Decimal(amount))))
                                .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
                                .foregroundStyle(entry.expense ? LedgerStyle.ink : LedgerStyle.teal)
                                .lineLimit(1).minimumScaleFactor(0.6).layoutPriority(1)
                                .contentTransition(hidden || reduceMotion ? .identity : .numericText(value: signedAmount))
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                }
                .accessibilityIdentifier("entry." + entry.id)
                if entry.splits == nil {
                    Button(action: toggleDetail) {
                        LedgerChevron(expanded: showingParts).font(.caption)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(showingParts ? "收起账单" : "展开账单")
                    .accessibilityIdentifier(detailPrefix + "detail." + entry.id)
                }
            }
            if let parts = entry.splits {
                Button(action: toggleDetail) {
                    HStack {
                        Text("拆分明细 · \(parts.count) 类")
                        Spacer()
                        LedgerChevron(expanded: showingParts)
                    }
                    .font(.subheadline).foregroundStyle(LedgerStyle.secondary)
                    .padding(.leading, typeSize.isAccessibilitySize ? 0 : 54)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier(detailPrefix + "splits." + entry.id)
            }
            if showingParts {
                detail
                    .scaleEffect(awaitingLayout && !reduceMotion ? 0.85 : 1, anchor: .topLeading)
                    .opacity(awaitingLayout && !reduceMotion ? 0 : 1)
                    .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { ready in
                        guard ready, showingParts, awaitingLayout else { return }
                        withAnimation(LedgerMotion.liquid.animation(reduceMotion: reduceMotion), completionCriteria: .removed) {
                            awaitingLayout = false
                        } completion: {
                            // iOS 17 没有列表几何回调。详情完成布局后补定位，已处理或取消的请求不会再滚动。
                            Task { @MainActor in
                                await Task.yield()
                                if showingParts { list.reveal(entry.id) }
                            }
                        }
                    }
            }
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
        .transaction(value: hidden) { $0.disablesAnimations = true; $0.animation = nil }
        .onChange(of: entry.note) { _, _ in expanded = false }
        .onDisappear { list.cancel(entry.id) }
    }

    private func toggleDetail() {
        if showingParts {
            list.cancel(entry.id)
        } else {
            onExpand()
            list.pending = entry.id
        }
        showingParts.toggle()
        awaitingLayout = showingParts
    }

    // 从分类明细展开时也保留整笔构成，避免把局部金额当成账户扣款。
    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("记账日", value: entry.date)
            LabeledContent("账户", value: account ?? "未关联账户")
            if let parts = entry.splits {
                if !hidden && !typeSize.isAccessibilitySize {
                    let items = parts.prefix(LiquidItem.visibleLimit).map {
                        LiquidItem(id: $0.category, name: ExpensePath($0.category).child ?? $0.category, amount: Decimal($0.amount))
                    }
                    LiquidCluster(items: items) { _ in if store.canEdit(entry) { edit() } }
                }
                ForEach(parts) { part in
                    LabeledContent(part.category) { detailAmount(part.amount) }
                }
            } else {
                LabeledContent("分类", value: entry.category)
            }
            Divider()
            LabeledContent(entry.expense ? "整笔支出" : "整笔收入") { detailAmount(entry.amount) }
                .fontWeight(.semibold)
                .accessibilityIdentifier(detailPrefix + "whole." + entry.id)
        }
        .font(.subheadline.monospacedDigit())
        .padding(12)
        .background(LedgerStyle.paper, in: RoundedRectangle(cornerRadius: 16))
        .padding(.vertical, 6)
    }

    private func detailAmount(_ cents: Int) -> some View {
        let value = hidden ? nil : LedgerMoney.display(Decimal(cents))
        return Text(value ?? "••••").accessibilityLabel(value ?? "金额已隐藏")
    }

    private var signedAmount: Double { Double(entry.expense ? -amount : amount) }

    private var note: some View {
        Text("备注　" + entry.note).multilineTextAlignment(.leading)
    }
}
