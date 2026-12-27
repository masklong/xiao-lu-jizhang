import SwiftUI

// 新记录在打开草稿时分配标识，同一编辑过程中的重试复用该标识。
struct EntryDraft: Identifiable {
    let id = UUID()
    let entry: Entry?
    let date: Date
}

struct EntryEditor: View {
    private enum Field {
        case amount, note
    }

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focus: Field?
    @State private var expense: Bool
    @State private var amount: String
    @State private var category: String
    @State private var note: String
    @State private var date: Date
    @State private var confirmingDeletion = false

    let draft: EntryDraft
    let onSave: (Date) -> Void

    init(draft: EntryDraft, onSave: @escaping (Date) -> Void) {
        self.draft = draft
        self.onSave = onSave
        let item = draft.entry
        _expense = State(initialValue: item?.expense ?? true)
        _amount = State(initialValue: item.map { LedgerMoney.input($0.amount) } ?? "")
        _category = State(initialValue: item?.category ?? LedgerCategory.expenses[0])
        _note = State(initialValue: item?.note ?? "")
        _date = State(initialValue: draft.date)
    }

    private var categories: [String] {
        let defaults = expense ? LedgerCategory.expenses : LedgerCategory.income
        if let entry = draft.entry, entry.expense == expense, !defaults.contains(entry.category) {
            return defaults + [entry.category]
        }
        return defaults
    }

    private var noteTooLong: Bool {
        note.trimmed.unicodeScalars.count > Entry.maxNoteLength
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack(spacing: 4) {
                        kindButton(true)
                        kindButton(false)
                    }
                    .padding(4)
                    .background(LedgerStyle.surface, in: Capsule())
                    amountField
                    categoryGrid
                    metadata
                    if let entry = draft.entry {
                        deleteButton(entry)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LedgerStyle.paper)
            .navigationTitle(draft.entry == nil ? "记一笔" : "编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(store.busy)
                        .accessibilityIdentifier("editor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(store.busy || LedgerMoney.cents(amount) == nil || noteTooLong)
                        .accessibilityIdentifier("editor.save")
                }
            }
            .disabled(store.busy)
            .interactiveDismissDisabled(store.busy)
            .onAppear { if draft.entry == nil { focus = .amount } }
        }
        .tint(LedgerStyle.accent)
    }

    private func kindButton(_ isExpense: Bool) -> some View {
        let selected = expense == isExpense
        return Button {
            if !selected {
                expense = isExpense
                category = categories[0]
            }
        } label: {
            Text(isExpense ? "支出" : "收入")
                .font(.headline)
                .foregroundStyle(selected ? LedgerStyle.forest : LedgerStyle.ink)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(selected ? LedgerStyle.honey : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(isExpense ? "editor.expense" : "editor.income")
    }

    private var amountField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("¥")
                TextField("0.00", text: $amount)
                    .keyboardType(.decimalPad)
                    .focused($focus, equals: .amount)
                    .accessibilityLabel("金额（元）")
                    .accessibilityIdentifier("editor.amount")
            }
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .foregroundStyle(LedgerStyle.ink)
            .minimumScaleFactor(0.55)
            if !amount.isEmpty && LedgerMoney.cents(amount) == nil {
                Text("请输入大于零的金额，整数最多 10 位，小数最多 2 位")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private var hideKeyboard: some View {
        Button("收起键盘", systemImage: "keyboard.chevron.compact.down") { focus = nil }
            .labelStyle(.iconOnly)
            .font(.body)
            .frame(minWidth: 36, minHeight: 40)
            .foregroundStyle(LedgerStyle.accent)
    }

    private var categoryGrid: some View {
        let count = typeSize.isAccessibilitySize ? 2 : 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: count), spacing: 14) {
            ForEach(categories, id: \.self) { name in
                let selected = category == name
                Button {
                    category = name
                } label: {
                    VStack(spacing: 5) {
                        CategoryIcon(category: name, selected: selected)
                        Text(name)
                            .font(.subheadline.weight(selected ? .bold : .regular))
                            .foregroundStyle(LedgerStyle.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("category.\(name)")
            }
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 12) {
            DatePicker(selection: $date, displayedComponents: .date) {
                Label("日期", systemImage: "calendar")
            }
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .accessibilityIdentifier("editor.date")
            Divider()
            HStack {
                Image(systemName: "pencil.line").foregroundStyle(LedgerStyle.accent)
                TextField("备注（选填）", text: $note, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focus, equals: .note)
                    .accessibilityIdentifier("editor.note")
                if focus == .note { hideKeyboard }
            }
            .frame(minHeight: 36)
            if noteTooLong {
                Text("备注超过 \(Entry.maxNoteLength) 字，请精简后再保存")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private func deleteButton(_ entry: Entry) -> some View {
        Button("删除记录", role: .destructive) { confirmingDeletion = true }
            .frame(minHeight: 44)
            .accessibilityIdentifier("editor.delete")
            .confirmationDialog("删除后，全家都将看不到这笔记录",
                                isPresented: $confirmingDeletion, titleVisibility: .visible) {
                Button("确认删除", role: .destructive) {
                    Task {
                        await store.run {
                            try await store.change(entry, method: "DELETE")
                            dismiss()
                        }
                    }
                }
            }
    }

    private func save() {
        guard let cents = LedgerMoney.cents(amount), !noteTooLong else { return }
        let item = Entry(id: draft.entry?.id ?? draft.id.uuidString.lowercased(), amount: cents,
                         kind: expense ? "expense" : "income", category: category,
                         date: LedgerDate.key(date), note: note.trimmed, author: nil,
                         revision: draft.entry?.revision)
        Task {
            await store.run {
                try await store.change(item, method: draft.entry == nil ? "POST" : "PUT")
                onSave(date)
                dismiss()
            }
        }
    }
}
