import SwiftUI

// 新记录在打开草稿时分配标识，同一编辑过程中的重试复用该标识。
struct EntryDraft: Identifiable {
    let id = UUID()
    let entry: Entry?
    let date: Date
    let bookId: String
}

struct EntryEditor: View {
    private enum Field {
        case amount, note
    }

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Namespace private var kindSelection
    @FocusState private var focus: Field?
    @State private var expense: Bool
    @State private var amount: String
    @State private var category: String
    @State private var note: String
    @State private var date: Date
    @State private var bookId: String
    @State private var accountId: String?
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
        _bookId = State(initialValue: draft.bookId)
        _accountId = State(initialValue: item?.accountId)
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
                VStack(spacing: 14) {
                    LedgerGlassGroup(spacing: 0) {
                        HStack(spacing: 4) {
                            kindButton(true)
                            kindButton(false)
                        }
                        .animation(reducedMotion ? nil : .smooth(duration: 0.26), value: expense)
                    }
                    .padding(3)
                    .background(LedgerStyle.ink.opacity(0.06), in: Capsule())
                    amountField
                    categoryGrid
                        .padding(.vertical, 14)
                        .padding(.horizontal, 8)
                        .ledgerPanel()
                    metadata
                    if let entry = draft.entry {
                        deleteButton(entry)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .ledgerScene()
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
                .font(.headline.weight(selected ? .bold : .medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .ledgerSelection(selected, in: kindSelection)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(isExpense ? "editor.expense" : "editor.income")
    }

    private var amountField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("¥").foregroundStyle(LedgerStyle.accent)
                TextField("0.00", text: $amount)
                    .keyboardType(.decimalPad)
                    .focused($focus, equals: .amount)
                    .accessibilityLabel("金额（元）")
                    .accessibilityIdentifier("editor.amount")
                if focus == .amount { hideKeyboard }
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
        .padding(18)
        .ledgerHero()
    }

    private var hideKeyboard: some View {
        Button {
            focus = nil
        } label: {
            Label("收起键盘", systemImage: "keyboard.chevron.compact.down")
                .labelStyle(.iconOnly)
                .font(.body)
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .ledgerGlass(in: Circle())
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
                            .foregroundStyle(selected ? LedgerStyle.accent : LedgerStyle.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("category.\(name)")
            }
        }
    }

    // 新流水不默认扣减任何账户。编辑旧流水时保留已归档的原账户。
    @ViewBuilder private var associations: some View {
        if store.accounts.contains(where: { !$0.archived || $0.id == draft.entry?.accountId }) {
            Menu {
                Button("不关联账户") { accountId = nil }
                ForEach(store.accounts.filter { !$0.archived || $0.id == draft.entry?.accountId }) { account in
                    Button {
                        accountId = account.id
                    } label: {
                        Label(account.name + (account.archived ? "（已归档）" : ""), systemImage: AssetKind.symbol(account.kind))
                    }
                    .accessibilityIdentifier("editor.account." + account.id)
                }
            } label: {
                selectionRow(title: "账户", icon: "creditcard",
                             value: store.accounts.first { $0.id == accountId }?.name ?? "不关联账户")
            }
            .accessibilityIdentifier("editor.account")
            Divider()
        }
        if store.books.filter({ !$0.archived }).count > 1 {
            Menu {
                ForEach(store.books.filter { !$0.archived }) { book in
                    Button {
                        bookId = book.id
                    } label: { Label(book.name, systemImage: book.icon) }
                }
            } label: {
                selectionRow(title: "账本", icon: "books.vertical",
                             value: store.books.first { $0.id == bookId }?.name ?? "请选择账本")
            }
            .accessibilityIdentifier("editor.book")
            Divider()
        }
    }

    private func selectionRow(title: String, icon: String, value: String) -> some View {
        HStack {
            Label(title, systemImage: icon).foregroundStyle(LedgerStyle.ink)
            Spacer()
            Text(value).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.caption)
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 12) {
            associations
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
        .ledgerPanel()
    }

    private func deleteButton(_ entry: Entry) -> some View {
        Button(role: .destructive) {
            confirmingDeletion = true
        } label: {
            Label("删除记录", systemImage: "trash")
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Capsule())
        }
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
                         revision: draft.entry?.revision, bookId: bookId, accountId: accountId)
        Task {
            await store.run {
                try await store.change(item, method: draft.entry == nil ? "POST" : "PUT")
                onSave(date)
                dismiss()
            }
        }
    }
}
