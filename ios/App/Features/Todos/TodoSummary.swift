import SwiftUI

// 进度按到期日归属，补缴跨月不挪动期次。实际支出只读取仍存在的关联流水。
struct TodoSummary {
    let pending: [TodoOccurrence]
    let history: [TodoResult]
    let skipped: Int
    let unpaid: Decimal
    let unknown: Int
    let paid: [Entry]
    let actual: Decimal
    var total: Int { pending.count + history.count }
    var completed: Int { history.count - skipped }

    init(todos: TodoCollection, period: String, entries: [String: Entry]) {
        let month = period.count == 7
        let start = month ? period + "-01" : period
        let handled = todos.handled
        let due = todos.plans.flatMap {
            $0.pending(today: start, handled: handled, future: month ? 31 : 1, includePast: false)
        }.filter { $0.due.hasPrefix(period) }
        pending = due.sorted(by: TodoOccurrence.ordered)
        let results = todos.results.filter { $0.due.hasPrefix(period) }
        history = results
        skipped = results.filter { $0.action == .skip }.count
        let links = Dictionary(uniqueKeysWithValues: (todos.reopened ?? []).compactMap { open -> (String, Entry)? in
            guard let id = open.entryId, let entry = entries[id] else { return nil }
            return (open.id, entry)
        })
        let expected = due.filter { links[$0.id] == nil }.compactMap(\.plan.spec.expense)
        unpaid = expected.reduce(Decimal.zero) { $0 + Decimal($1.amount ?? 0) }
        unknown = expected.filter { $0.amount == nil }.count
        let recorded = results.compactMap { $0.entryId.flatMap { entries[$0] } }
        paid = (recorded + due.compactMap { links[$0.id] }).filter(\.expense)
        actual = paid.reduce(Decimal.zero) { $0 + Decimal($1.amount) }
    }
}

struct TodoMonthView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false
    @State private var month = Date()
    @State private var entry: EntryDraft?

    var body: some View {
        let data = TodoSummary(todos: store.todos, period: LedgerDate.monthKey(month), entries: store.snapshot?.entriesByID ?? [:])
        NavigationStack {
            List {
                Section {
                    HStack {
                        monthButton(-1)
                        Spacer()
                        Text(LedgerDate.monthTitle(month)).font(.headline)
                        Spacer()
                        monthButton(1)
                    }
                    if data.total > 0 {
                        LabeledContent("当月到期", value: "\(data.total) 项")
                        ProgressView(value: Double(data.history.count), total: Double(data.total)).tint(LedgerStyle.mint)
                        Text("完成 \(data.completed) 项 · 跳过 \(data.skipped) 项 · 待处理 \(data.pending.count) 项")
                            .font(.subheadline)
                    } else {
                        Text("这个月没有到期事项").foregroundStyle(LedgerStyle.secondary)
                    }
                }
                Section {
                    LabeledContent("待缴费用", value: display(data.unpaid))
                    if data.unknown > 0 { Text("另有 \(data.unknown) 项金额待定").font(.footnote) }
                    LabeledContent("关联支出", value: display(data.actual))
                } footer: {
                    Text("按到期月汇总当前空间的所有账本。待缴金额只统计已知金额，保留的账目计入关联支出。实际月度收支按记账日期统计。")
                }
                if !data.pending.isEmpty {
                    Section("待处理") {
                        ForEach(data.pending) { item in
                            LabeledContent {
                                if let saved = store.retainedEntry(for: item.id) {
                                    bill(saved)
                                }
                                else if let preset = item.plan.spec.expense {
                                    Text(preset.amount.map { display(Decimal($0)) } ?? "金额待定")
                                }
                            } label: {
                                Text(item.plan.spec.title)
                                Text(item.due)
                            }
                        }
                    }
                }
                if !data.history.isEmpty {
                    Section("处理记录") {
                        ForEach(data.history) { result in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(result.title).font(.headline)
                                Text(result.due + (result.action == .skip ? " · 已跳过" : " · 已完成"))
                                    .font(.caption).foregroundStyle(LedgerStyle.secondary)
                                if let id = result.entryId {
                                    if let saved = store.snapshot?.entriesByID[id] {
                                        bill(saved)
                                    } else { Text("关联账目已删除").font(.caption) }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("月度待办").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.accessibilityIdentifier("todo.month.close") }
            }
            .sheet(item: $entry) { draft in
                EntryEditor(draft: draft, onRemoved: {}) { _, _ in }.reportErrors(store).ledgerSheet()
            }
        }.ledgerSheet()
    }

    private func bill(_ saved: Entry) -> some View {
        Button("查看账单 · " + display(Decimal(saved.amount))) {
            if let book = saved.bookId, let date = LedgerDate.date(saved.date) {
                entry = EntryDraft(entry: saved, date: date, bookId: book)
            }
        }.buttonStyle(.borderless)
    }

    private func display(_ value: Decimal) -> String { hidden ? "••••" : LedgerMoney.display(value) }

    private func monthButton(_ delta: Int) -> some View {
        Button {
            if let next = LedgerDate.shift(month, months: delta) { month = next }
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right").frame(width: 44, height: 44)
        }.buttonStyle(.borderless).accessibilityLabel(delta < 0 ? "上个月" : "下个月")
    }
}
