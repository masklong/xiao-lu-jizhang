import SwiftUI

struct AssetAccountEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var account: LedgerAccount
    @State private var opening = ""
    @State private var negative = false

    init(account: LedgerAccount?) {
        _account = State(initialValue: account ?? LedgerAccount(name: "", kind: "cash", opening: 0))
    }

    private var creating: Bool { account.revision == 0 }

    private var duplicateName: Bool {
        store.accounts.contains { $0.id != account.id && $0.name == account.name.trimmed }
    }

    private var amount: Int? {
        if !creating { return account.opening }
        if opening.trimmed.isEmpty { return 0 }
        return AssetBalance.signed(opening, negative: negative)
    }

    var body: some View {
        Form {
            Section {
                TextField("账户名称", text: $account.name)
                    .accessibilityIdentifier("account.name")
                if account.name.trimmed.unicodeScalars.count > 32 {
                    Text("账户名称最多 32 个字符").font(.footnote).foregroundStyle(.red)
                } else if duplicateName {
                    Text("账户已存在，请同时检查已归档账户").font(.footnote).foregroundStyle(.red)
                }
            } footer: {
                Text("账户由所有账本共享。建议用简称，避免填写真实卡号。")
            }
            .listRowBackground(LedgerRowBackground())
            if creating {
                Section("账户类型") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62))], spacing: 12) {
                        ForEach(LedgerAccount.kinds, id: \.self) { kind in
                            kindButton(kind)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(LedgerRowBackground())
                Section("期初余额") {
                    AssetSignedInput(text: $opening, negative: $negative, identifier: "account.opening")
                }
                .listRowBackground(LedgerRowBackground())
            }
            Section {
                Toggle("计入家庭总额", isOn: $account.included)
                    .accessibilityIdentifier("account.included")
            } footer: {
                Text("关闭后仍可正常记账，账户余额不参与总资产、总负债和净资产计算。")
            }
            .listRowBackground(LedgerRowBackground())
        }
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(creating ? "添加账户" : "编辑账户")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }.disabled(store.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .disabled(!account.name.trimmed.validName || duplicateName || amount == nil || store.busy)
                    .accessibilityIdentifier("account.save")
            }
        }
    }

    private func kindButton(_ kind: String) -> some View {
        let selected = account.kind == kind
        return Button {
            // 只在尚未输入时切换正负默认值，避免改类型时反转已经输入的余额。
            if opening.trimmed.isEmpty { negative = AssetKind.isCredit(kind) }
            account.kind = kind
        } label: {
            VStack(spacing: 6) {
                AssetKindIcon(kind: kind, selected: selected)
                Text(AssetKind.title(kind))
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(LedgerStyle.ink)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("account.kind." + kind)
    }

    private func save() {
        guard let amount else { return }
        var value = account
        value.name = account.name.trimmed
        value.opening = amount
        Task {
            await store.run {
                try await store.saveAccount(value)
                dismiss()
            }
        }
    }
}

// 货币符号与输入值分开，保持原有的金额校验和小数键盘。
private struct AssetMoneyField: View {
    @Binding var text: String
    let identifier: String

    var body: some View {
        HStack(spacing: 8) {
            Text("¥").foregroundStyle(LedgerStyle.accent).accessibilityHidden(true)
            TextField("0.00", text: $text)
                .keyboardType(.decimalPad)
                .foregroundStyle(LedgerStyle.ink)
                .accessibilityIdentifier(identifier)
        }
        .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
    }
}

private struct AssetSignedInput: View {
    @Binding var text: String
    @Binding var negative: Bool
    let identifier: String

    var body: some View {
        Picker("余额方向", selection: $negative) {
            Text("余额").tag(false)
            Text("欠款").tag(true)
        }
        .pickerStyle(.segmented)
        AssetMoneyField(text: $text, identifier: identifier)
        if !text.trimmed.isEmpty && AssetBalance.signed(text, negative: negative) == nil {
            Text("请输入金额，整数最多 10 位，小数最多 2 位").font(.footnote).foregroundStyle(.red)
        }
    }
}

struct AssetMovementEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID().uuidString.lowercased()
    @State private var source: String
    @State private var destination: String
    @State private var text = ""
    @State private var note = ""
    @State private var date = Date()
    @State private var negative: Bool
    let balance: Decimal?
    let hidden: Bool

    init(accounts: [LedgerAccount], preferred: LedgerAccount?, balance: Decimal? = nil, hidden: Bool) {
        let active = accounts.filter { !$0.archived }
        let first = preferred ?? active.first
        let second = active.first { $0.id != first?.id }
        // 从信用卡或贷款详情进入时默认是还款，仍允许手动交换方向。
        let repay = balance == nil && first.map { AssetKind.isCredit($0.kind) } == true
        _source = State(initialValue: (repay ? second : first)?.id ?? "")
        _destination = State(initialValue: (repay ? first : second)?.id ?? "")
        _negative = State(initialValue: (balance ?? 0) < 0)
        self.balance = balance
        self.hidden = hidden
    }

    private var active: [LedgerAccount] { store.accounts.filter { !$0.archived } }
    private var noteTooLong: Bool { note.trimmed.unicodeScalars.count > Entry.maxNoteLength }

    private var movement: LedgerMovement? {
        guard !noteTooLong, active.contains(where: { $0.id == source }) else { return nil }
        let day = LedgerDate.key(date)
        if let balance {
            guard let target = AssetBalance.signed(text, negative: negative),
                  let change = AssetBalance.adjustment(from: balance, to: target) else { return nil }
            return LedgerMovement(id: id, kind: "adjustment", accountId: source, amount: change.amount,
                                  date: day, note: note.trimmed, expectedBalance: change.before)
        }
        guard source != destination, active.contains(where: { $0.id == destination }),
              let amount = LedgerMoney.cents(text) else { return nil }
        return LedgerMovement(id: id, kind: "transfer", accountId: source, toAccountId: destination,
                              amount: amount, date: day, note: note.trimmed)
    }

    var body: some View {
        Form {
            if let balance {
                Section {
                    Text(active.first { $0.id == source }?.name ?? "账户不可用")
                    LabeledContent("当前余额") { AssetAmount(balance: balance, hidden: hidden) }
                }
                .listRowBackground(LedgerRowBackground())
                Section("调整后的余额") {
                    AssetSignedInput(text: $text, negative: $negative, identifier: "movement.amount")
                    if let value = movement, !hidden {
                        LabeledContent(value.amount > 0 ? "调增" : "调减",
                                       value: LedgerMoney.display(abs(Decimal(value.amount))))
                    } else if !text.isEmpty, movement == nil, !noteTooLong,
                              AssetBalance.signed(text, negative: negative) != nil {
                        Text("余额未变化或调整额度超限").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(LedgerRowBackground())
            } else {
                Section {
                    accountMenu(from: true)
                    accountMenu(from: false)
                } footer: {
                    Text("还款时，将信用卡或贷款设为转入账户。")
                }
                .listRowBackground(LedgerRowBackground())
                Section("转账金额") {
                    AssetMoneyField(text: $text, identifier: "movement.amount")
                    if !text.isEmpty && LedgerMoney.cents(text) == nil {
                        Text("请输入大于零的金额，整数最多 10 位，小数最多 2 位").font(.footnote).foregroundStyle(.red)
                    }
                }
                .listRowBackground(LedgerRowBackground())
            }
            Section {
                DatePicker("日期", selection: $date, displayedComponents: .date)
                    .environment(\.calendar, Calendar(identifier: .gregorian))
                TextField("备注（选填）", text: $note, axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("movement.note")
                if noteTooLong {
                    Text("备注最多 \(Entry.maxNoteLength) 个字符").font(.footnote).foregroundStyle(.red)
                }
            } footer: {
                Text("仅更新家庭账户余额，不计入账本收支，不会发起真实资金交易。")
            }
            .listRowBackground(LedgerRowBackground())
        }
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(balance == nil ? "转账还款" : "调整余额")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }.disabled(store.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .disabled(movement == nil || store.busy)
                    .accessibilityIdentifier("movement.save")
            }
        }
    }

    private func accountMenu(from: Bool) -> some View {
        let selected = from ? source : destination
        return Menu {
            ForEach(active) { account in
                Button {
                    if from {
                        if destination == account.id { destination = source }
                        source = account.id
                    } else {
                        if source == account.id { source = destination }
                        destination = account.id
                    }
                } label: {
                    Label(account.name, systemImage: account.id == selected ? "checkmark" : AssetKind.symbol(account.kind))
                }
            }
        } label: {
            HStack {
                Label(from ? "转出账户" : "转入账户",
                      systemImage: from ? "arrow.up.right.circle" : "arrow.down.left.circle")
                    .foregroundStyle(LedgerStyle.ink)
                    .layoutPriority(1)
                Spacer()
                Text(active.first { $0.id == selected }?.name ?? "请选择账户")
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
        }
        .accessibilityIdentifier(from ? "movement.from" : "movement.to")
    }

    private func save() {
        guard let movement else { return }
        Task {
            await store.run {
                try await store.saveMovement(movement)
                dismiss()
            }
        }
    }
}
