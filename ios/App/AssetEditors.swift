import SwiftUI

struct AssetAccountEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var original: LedgerAccount
    @State private var account: LedgerAccount
    @State private var opening = ""
    @State private var negative = false
    @State private var showingOpeningHelp = false
    @State private var confirmingExclusion = false
    let hidden: Bool

    init(account: LedgerAccount?, hidden: Bool) {
        self.hidden = hidden
        let initial = account ?? LedgerAccount(name: "", kind: "cash", opening: 0)
        _original = State(initialValue: initial)
        _account = State(initialValue: initial)
    }

    private var creating: Bool { account.revision == 0 }

    private var changed: Bool {
        account.name.trimmed != original.name || account.kind != original.kind ||
            account.included != original.included || !opening.trimmed.isEmpty
    }

    private var amount: Int? {
        if !creating { return account.opening }
        if opening.trimmed.isEmpty { return 0 }
        return AssetBalance.signed(opening, negative: negative)
    }

    // 已有账户取所有账本合计后的余额，新建时按当前期初金额预览。
    private var exclusionBalance: Decimal? {
        if creating { return amount.map { Decimal($0) } }
        return store.assetSummary.balances[account.id]
    }

    private var included: Binding<Bool> {
        Binding(get: { account.included }, set: { enabled in
            if !enabled, let balance = exclusionBalance, balance != 0 {
                confirmingExclusion = true
            } else {
                account.included = enabled
            }
        })
    }

    var body: some View {
        let name = account.name.trimmed
        let nameTooLong = name.unicodeScalars.count > 32
        let duplicate = store.accounts.first { $0.id != account.id && $0.name == name }
        let updated = store.accounts.first { $0.id == account.id && $0 != original }
        Form {
            if let updated {
                Section {
                    let inclusion = updated.included ? "计入家庭总额" : "不计入家庭总额"
                    Text("最新账户为「\(updated.displayName)」，\(inclusion)。")
                    Button("使用新版", systemImage: "arrow.clockwise") {
                        original = updated
                        account = updated
                        opening = ""
                    }
                    .accessibilityHint("只替换当前草稿，不修改家人的账户")
                    .accessibilityIdentifier("account.reload")
                }
                .listRowBackground(LedgerRowBackground())
            }
            Section {
                HStack(spacing: 12) {
                    AssetKindIcon(kind: account.kind)
                    TextField("账户名称", text: $account.name)
                        .font(.headline)
                        .submitLabel(.done)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("account.name")
                }
                if nameTooLong {
                    Text("账户名称最多 32 个字符").font(.footnote).foregroundStyle(.red)
                } else if let duplicate {
                    Text(duplicate.archived ? "同名账户已归档，可在「已归档」中恢复。" : "已有同名账户，请换个名称。")
                        .font(.footnote).foregroundStyle(.red)
                }
                // 两个输入区放在一起，即使小屏弹出键盘也能核对金额及正负方向。
                if creating {
                    AssetSignedInput(text: $opening, negative: $negative, identifier: "account.opening", title: "期初金额")
                }
                if creating, let amount, amount != 0 {
                    Button {
                        withAnimation(LedgerMotion.reveal.animation(reduceMotion: reduceMotion)) {
                            showingOpeningHelp.toggle()
                        }
                    } label: {
                        Label("怎样避免重复计算旧流水？", systemImage: showingOpeningHelp ? "chevron.up.circle" : "info.circle")
                            .ledgerSymbol(showingOpeningHelp)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .font(.footnote)
                    .accessibilityIdentifier("account.openingHelp")
                    .accessibilityValue(showingOpeningHelp ? "已展开" : "已收起")
                    if showingOpeningHelp {
                        Text("例如，期初金额填的是 5 月 1 日结束时的余额，就只关联 5 月 2 日起的流水。旧流水不会自动关联。")
                            .font(.footnote).foregroundStyle(LedgerStyle.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("account.openingExplanation")
                    }
                }
            } footer: {
                if !creating || amount == nil || amount == 0 {
                    Text(creating ? "所有账本共用，请勿填写真实卡号。期初金额留空按零计算。" : "所有账本共用，请勿填写真实卡号。")
                }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerRowBackground())
            .ledgerMotion(.feedback, value: nameTooLong || duplicate != nil)
            if creating {
                Section("账户类型") {
                    let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4)
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(LedgerAccount.kinds, id: \.self) { kind in
                            kindButton(kind)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(LedgerRowBackground())
            }
            Section {
                Toggle("计入家庭总额", isOn: included)
                    .accessibilityIdentifier("account.included")
            } footer: {
                Text("关闭后仍可记账，余额不计入家庭资产和负债。")
            }
            .listRowBackground(LedgerRowBackground())
            if !creating && changed && updated == nil {
                Button("还原本次修改", systemImage: "arrow.uturn.backward") { account = original }
                    .accessibilityIdentifier("account.reset")
                    .listRowBackground(LedgerRowBackground())
            }
        }
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .scrollDismissesKeyboard(.interactively)
        .ledgerMotion(.reveal, value: updated != nil)
        .navigationTitle(creating ? "添加账户" : "编辑账户")
        .alert("不计入家庭总额？", isPresented: $confirmingExclusion) {
            Button("确认不计入") { account.included = false }
                .accessibilityIdentifier("account.confirmExclusion")
            Button("取消", role: .cancel) {}
        } message: {
            if let balance = exclusionBalance {
                Text(AssetBalance.exclusionImpact(balance: balance, hidden: hidden))
                    .accessibilityIdentifier("account.exclusionImpact")
            }
        }
        .editorActions("account", busy: store.busy, dismiss: dismiss,
                       canSave: changed && updated == nil && name.validName && duplicate == nil && amount != nil,
                       changed: changed, save: save)
    }

    private func kindButton(_ kind: String) -> some View {
        let selected = account.kind == kind
        return Button {
            // 只在尚未输入时切换正负默认值，避免改类型时反转已经输入的余额。
            if !selected && opening.trimmed.isEmpty { negative = AssetKind.isCredit(kind) }
            account.kind = kind
        } label: {
            VStack(spacing: 6) {
                AssetKindIcon(kind: kind, selected: selected)
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption.bold())
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, LedgerStyle.action)
                                .background(.white, in: Circle())
                                .transition(.ledgerCheck)
                                .accessibilityHidden(true)
                        }
                    }
                Text(AssetKind.appearance(kind).title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? LedgerStyle.accent : LedgerStyle.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .ledgerMotion(.selection, value: selected)
        }
        .ledgerPress()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("account.kind." + kind)
    }

    private func save() {
        guard let amount else { return }
        var value = account
        value.name = account.name.trimmed
        value.opening = amount
        Task {
            await store.runSaving {
                if try await store.saveAccount(value) { dismiss() }
            }
        }
    }
}

// 货币符号与输入值分开，保持原有的金额校验和小数键盘。
private struct AssetMoneyField: View {
    @Binding var text: String
    let identifier: String
    @FocusState private var focus: EditorField?

    var body: some View {
        HStack(spacing: 8) {
            Text("¥").foregroundStyle(LedgerStyle.accent).accessibilityHidden(true)
            TextField("0.00", text: $text)
                .focused($focus, equals: .amount)
                .keyboardType(.decimalPad)
                .foregroundStyle(LedgerStyle.ink)
                .accessibilityLabel("金额（元）")
                .accessibilityIdentifier(identifier)
            if focus == .amount { HideKeyboardButton(focus: $focus) }
        }
        .ledgerMotion(.feedback, value: focus == .amount)
        .frame(minHeight: 44)
        .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
    }
}

private struct AssetSignedInput: View {
    @Binding var text: String
    @Binding var negative: Bool
    let identifier: String
    var title: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.ledgerRow(spacing: 12)
        layout {
            if let title {
                Text(title).font(.subheadline.weight(.medium))
                if !typeSize.isAccessibilitySize { Spacer() }
            }
            Picker("余额方向", selection: $negative) {
                Text("余额").tag(false)
                Text("欠款").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: title == nil ? .infinity : 172)
        }
        .listRowSeparator(.hidden)
        let error = LedgerMoney.inputError(text, allowZero: true)
        Group {
            AssetMoneyField(text: $text, identifier: identifier)
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).ledgerReplacement(error)
            }
        }
        .ledgerMotion(.feedback, value: error != nil)
    }
}

struct AssetMovementEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var reversed = false
    @State private var id = UUID().uuidString.lowercased()
    @State private var source: String
    @State private var destination: String
    @State private var text = ""
    @State private var filledDebt: AssetBalance.DebtFill?
    @State private var note = ""
    @State private var date: Date
    @State private var initial: (source: String, destination: String, date: Date)
    @State private var negative: Bool
    let balance: Decimal?
    let hidden: Bool
    @State private var checkedBalance: Decimal?
    @State private var resolution: AssetMovementResolution?
    @State private var repayment: AssetBalance.RepaymentReview?
    @Binding private var savedMovement: LedgerMovement?

    init(accounts: [LedgerAccount], preferred: LedgerAccount?, balance: Decimal? = nil, hidden: Bool,
         savedMovement: Binding<LedgerMovement?>) {
        let active = accounts.filter { !$0.archived }
        let first = preferred ?? active.first
        let second = active.first { $0.id != first?.id }
        // 从信用卡或贷款详情进入时默认是还款，仍允许手动交换方向。
        let repay = balance == nil && first.map { AssetKind.isCredit($0.kind) } == true
        let from = (repay ? second : first)?.id ?? ""
        let to = (repay ? first : second)?.id ?? ""
        let now = Date()
        _initial = State(initialValue: (from, to, now))
        _date = State(initialValue: now)
        _source = State(initialValue: from)
        _destination = State(initialValue: to)
        _negative = State(initialValue: (balance ?? 0) < 0)
        _checkedBalance = State(initialValue: balance)
        _savedMovement = savedMovement
        self.balance = balance
        self.hidden = hidden
    }

    private var changed: Bool {
        !text.isEmpty || !note.isEmpty || source != initial.source || destination != initial.destination
            || date != initial.date || negative != ((balance ?? 0) < 0)
    }

    private var latestBalance: Decimal? {
        guard let checkedBalance, let current = store.assetSummary.balances[source],
              checkedBalance != current else { return nil }
        return current
    }

    private var activeAccounts: [LedgerAccount] { store.accounts.filter { !$0.archived } }
    private var noteTooLong: Bool { note.trimmed.unicodeScalars.count > Entry.maxNoteLength }

    // 只允许撤销系统刚刚填入的金额，用户手动改动后立刻交还输入权。
    private var transferInput: Binding<String> {
        Binding(get: { text }, set: {
            text = $0
            filledDebt = nil
            if resolution == .repaymentChanged { resolution = nil }
        })
    }

    private var needsNewDebt: Bool {
        guard let filledDebt else { return false }
        return !filledDebt.matches(destination: destination, balances: store.assetSummary.balances)
    }

    private var unconfirmed: Bool {
        if case .pending = resolution { return true }
        return false
    }

    private func movement(in active: [LedgerAccount]) -> LedgerMovement? {
        guard !noteTooLong, active.contains(where: { $0.id == source }) else { return nil }
        let day = LedgerDate.key(date)
        if let balance = checkedBalance {
            guard let target = AssetBalance.signed(text, negative: negative),
                  let change = AssetBalance.adjustment(from: balance, to: target) else { return nil }
            return LedgerMovement(id: id, kind: "adjustment", accountId: source, amount: change.amount,
                                  date: day, note: note.trimmed, expectedBalance: change.before)
        }
        guard let amount = LedgerMoney.cents(text) else { return nil }
        return AssetBalance.transfer(id: id, source: source, destination: destination, amount: amount,
                                     date: day, note: note.trimmed, fill: filledDebt, accounts: active,
                                     balances: store.assetSummary.balances)
    }

    var body: some View {
        let active = activeAccounts
        let target = active.first { $0.id == destination }
        let repaying = target.map { AssetKind.isCredit($0.kind) } == true
        let movement = movement(in: active)
        let blocked = resolution?.blocksEditing == true
        Form {
            if let balance = checkedBalance {
                balanceSection(active, balance: balance)
                    .ledgerMotion(.reveal, value: latestBalance != nil)
                Section("调整后的余额") {
                    AssetSignedInput(text: $text, negative: $negative, identifier: "movement.amount")
                    if latestBalance == nil, let value = movement, !hidden {
                        let difference = abs(Decimal(value.amount))
                        LabeledContent {
                            Text(LedgerMoney.display(difference)).monospacedDigit().ledgerNumber(difference)
                        } label: {
                            Text(value.amount > 0 ? "调增" : "调减").ledgerReplacement(value.amount > 0)
                        }
                    } else if latestBalance == nil, movement == nil, !noteTooLong,
                              active.contains(where: { $0.id == source }),
                              let target = AssetBalance.signed(text, negative: negative) {
                        Text(balance == Decimal(target) ? "余额已是目标金额，无需调账。" : "调整差额超过单笔上限。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerRowBackground())
            } else {
                Section {
                    let layout = typeSize.ledgerRow(spacing: 8)
                    layout {
                        accountMenu(active, from: true, movement: movement)
                        Button(action: swapAccounts) {
                            Label("互换转出与转入账户", systemImage: typeSize.isAccessibilitySize ? "arrow.up.arrow.down" : "arrow.left.arrow.right")
                                .labelStyle(.iconOnly)
                                .font(.body.weight(.semibold))
                                .rotationEffect(.degrees(reversed ? 180 : 0))
                                .ledgerMotion(.change, value: reversed)
                                .frame(width: 44, height: 44)
                                .foregroundStyle(LedgerStyle.accent)
                                .background(LedgerStyle.sky, in: Circle())
                        }
                        .ledgerPress()
                        .disabled(source.isEmpty || destination.isEmpty)
                        .accessibilityIdentifier("movement.swap")
                        accountMenu(active, from: false, movement: movement)
                    }
                } footer: {
                    if active.count < 2 {
                        Text("可用账户不足两个，请先添加或恢复账户。")
                    } else if target == nil || !active.contains(where: { $0.id == source }) {
                        Text("所选账户已归档或移除，请重新选择。")
                    } else if !repaying, active.contains(where: { $0.id == source && AssetKind.isCredit($0.kind) }) {
                        Text("要还款？点中间的箭头对调账户。")
                    }
                }
                .listRowBackground(LedgerRowBackground())
                let error = LedgerMoney.inputError(text)
                Section {
                    AssetMoneyField(text: transferInput, identifier: "movement.amount")
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red).ledgerReplacement(error)
                    }
                    repaymentControls(target, active: active)
                } header: {
                    Text(repaying ? "还款金额" : "转账金额").ledgerReplacement(repaying)
                }
                .ledgerMotion(.feedback, value: error != nil)
                .ledgerMotion(.feedback, value: filledDebt != nil)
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
                Text(balance == nil ? "只记账，不会实际转账，也不计入收支。" : "只调整账面余额，不计入收支。")
            }
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerRowBackground())
            .ledgerMotion(.feedback, value: noteTooLong)
        }
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(balance == nil ? "转账还款" : "调整余额")
        .onChange(of: destination) { _, next in
            // 换转入账户和对调走同一条路径，手动输入的金额始终保留。
            if let filledDebt, filledDebt.accountID != next { transferInput.wrappedValue = "" }
            if resolution == .repaymentChanged { resolution = nil }
        }
        .disabled(blocked)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                recovery.transition(.ledgerReveal)
            }
            .ledgerMotion(.reveal, value: resolution)
        }
        .editorActions("movement", busy: store.busy, dismiss: dismiss,
                       canSave: !blocked && movement != nil && latestBalance == nil,
                       changed: changed, unconfirmed: unconfirmed) {
            guard let value = self.movement(in: activeAccounts) else { return }
            if let review = review(for: value) {
                repayment = review
            } else {
                submit(value)
            }
        }
        .alert("核对还款金额", isPresented: Binding(get: { repayment != nil }, set: { if !$0 { repayment = nil } }),
               presenting: repayment) { review in
            Button("确认还款") { submit(review.movement, approved: review) }
                .accessibilityIdentifier("movement.confirmOverpayment")
            Button("取消", role: .cancel) {}
        } message: { review in
            Text(review.message)
        }
    }

    @ViewBuilder private func repaymentControls(_ target: LedgerAccount?, active: [LedgerAccount]) -> some View {
        if needsNewDebt {
            let changedTarget = filledDebt?.accountID != destination
            Text(changedTarget ? "转入账户已变，之前填入的欠款不适用。请重新输入金额。" : "欠款已变化，请重新填入或手动输入还款金额。")
                .font(.footnote).foregroundStyle(LedgerStyle.secondary)
                .accessibilityIdentifier("movement.debtChanged")
        }
        if text.isEmpty || needsNewDebt, active.contains(where: { $0.id == source }),
           let cents = AssetBalance.repaymentAmount(for: target, balances: store.assetSummary.balances, hidden: hidden) {
            let title = needsNewDebt ? "填入最新欠款" : "填入全部欠款"
            Button("\(title) \(LedgerMoney.display(Decimal(cents)))") {
                text = LedgerMoney.input(cents)
                filledDebt = AssetBalance.DebtFill(accountID: destination, amount: cents)
                resolution = nil
            }
            .accessibilityIdentifier(needsNewDebt ? "movement.refillDebt" : "movement.fillDebt")
        }
        if filledDebt != nil {
            Button("撤销填入") { transferInput.wrappedValue = "" }
                .accessibilityIdentifier("movement.fillDebt")
        }
    }

    private func balanceSection(_ active: [LedgerAccount], balance: Decimal) -> some View {
        Section {
            if let account = active.first(where: { $0.id == source }) {
                Text(account.name)
                LabeledContent(latestBalance == nil ? "当前余额" : "上次核对的余额") {
                    AssetAmount(balance: balance, hidden: hidden)
                }
                if let latestBalance {
                    LabeledContent("最新余额") { AssetAmount(balance: latestBalance, hidden: hidden) }
                    Button("按最新余额重算") {
                        // 只更换计算基准，保留目标、备注和原标识，仍需用户再次点击保存。
                        checkedBalance = latestBalance
                        resolution = nil
                    }
                    .accessibilityIdentifier("movement.recalculate")
                }
            } else {
                Text("此账户已不可用，请返回账户列表核对。").foregroundStyle(.secondary)
            }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(LedgerRowBackground())
    }

    @ViewBuilder private var recovery: some View {
        if let resolution {
            VStack(spacing: 6) {
                switch resolution {
                case .pending(let movement):
                    Text("暂时无法确认是否保存，草稿还在。")
                    Button("核对这笔") {
                        Task {
                            await store.run {
                                resolve(try await store.verifyMovement(movement))
                            }
                        }
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("movement.verify")
                case .missing:
                    Text(latestBalance == nil ? "暂未查到这笔记录。草稿还在，核对后可再次保存。" : "余额已变化，请按最新余额重新核对差额。")
                case .repaymentChanged:
                    Text("转入账户余额已变化，请核对还款金额后再保存。")
                        .accessibilityIdentifier("movement.repaymentChanged")
                case .collision:
                    Text("这笔记录已变更或撤销，请返回查看账户明细。")
                case .saved:
                    EmptyView()
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(LedgerStyle.sky)
        }
    }

    private func review(for movement: LedgerMovement) -> AssetBalance.RepaymentReview? {
        AssetBalance.repaymentReview(for: movement, accounts: store.accounts,
                                     balances: store.assetSummary.balances, hidden: hidden)
    }

    private func submit(_ movement: LedgerMovement, approved: AssetBalance.RepaymentReview? = nil) {
        Task {
            await store.runSaving {
                // 确认期间若家人改过信用卡余额，旧提示不能代替对新结果的核对。
                guard movement == self.movement(in: activeAccounts), latestBalance == nil,
                      review(for: movement) == approved else {
                    throw Failure("账户已变化，请重新核对。")
                }
                resolve(try await store.recordMovement(movement))
            }
        }
    }

    private func resolve(_ result: AssetMovementResolution) {
        if result == .saved {
            savedMovement = store.movements.first { $0.id == id }
            dismiss()
        } else if result == .repaymentChanged && needsNewDebt {
            // 全额还款已在金额栏标出变化，避免重复提醒。
            resolution = nil
        } else {
            resolution = result
        }
    }

    // 菜单选中另一端和点箭头走同一路径，仅互换时转动方向标识。
    private func swapAccounts() {
        let previous = source
        source = destination
        destination = previous
        reversed.toggle()
    }

    private func accountMenu(_ active: [LedgerAccount], from: Bool, movement: LedgerMovement?) -> some View {
        let selected = from ? source : destination
        let account = active.first { $0.id == selected }
        return Menu {
            ForEach(active) { account in
                Button {
                    if account.id == (from ? destination : source) {
                        swapAccounts()
                    } else if from {
                        source = account.id
                    } else {
                        destination = account.id
                    }
                } label: {
                    let symbol = account.id == selected ? "checkmark" : AssetKind.appearance(account.kind).symbol
                    Label(account.name, systemImage: symbol)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(from ? "转出账户" : "转入账户").font(.footnote).foregroundStyle(LedgerStyle.secondary)
                HStack(spacing: 4) {
                    Text(account?.name ?? "请选择账户")
                        .multilineTextAlignment(.leading)
                        .font(.headline)
                        .lineLimit(2).minimumScaleFactor(0.8)
                        .ledgerReplacement(account?.name)
                    Image(systemName: "chevron.down").font(.caption.bold()).accessibilityHidden(true)
                }
                // 预览和资产页共用已校验的账面余额；隐藏状态不将金额放入视图或朗读内容。
                if !hidden, let movement, let balance = store.assetSummary.balances[selected],
                   let change = AssetBalance.changes(movement).first(where: { $0.id == selected }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("转后余额").font(.caption)
                        // 切换账户后直接显示该账户的余额，同一账户内才滚动数字。
                        AssetAmount(balance: balance + change.amount, hidden: false, font: .footnote.weight(.medium))
                            .id(selected)
                    }
                    .foregroundStyle(LedgerStyle.secondary)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .ledgerPress()
        .accessibilityIdentifier(from ? "movement.from" : "movement.to")
    }
}
