import SwiftUI

struct AssetDetail: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let id: String
    @Binding var hidden: Bool
    @State private var editor: AssetPanel?
    @State private var pending: AssetAction?

    var body: some View {
        let account = store.accounts.first { $0.id == id }
        List {
            if let account, let snapshot = store.snapshot, let balance = snapshot.assets.balances[id] {
                let history = snapshot.accountHistory(for: account)
                header(account, balance: balance)
                if store.allows(.write) { actions(account, balance: balance, canDelete: history.isEmpty) }
                Section("余额变动 · 所有账本") {
                    ForEach(history) { item in
                        row(item)
                    }
                    LabeledContent("期初余额") {
                        AssetAmount(balance: Decimal(account.opening), hidden: hidden)
                    }
                    .foregroundStyle(.secondary)
                }
                .listRowBackground(LedgerRowBackground())
                .listRowSeparator(.hidden)
            } else if editor == nil {
                RemovedAsset()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listSectionSpacing(16)
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .navigationTitle(account?.name ?? "账户详情")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                AssetVisibilityButton(hidden: $hidden)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { SyncFailureNotice() }
        .refreshable { await store.refresh() }
        .onChange(of: account == nil) { _, removed in
            // 原账户移除只取消旧操作。转账页仍能更换账户，保留金额、日期和备注。
            if removed { pending = nil }
        }
        .modifier(AssetPresentation(panel: $editor, hidden: $hidden))
        .confirmationDialog(pending?.message(accounts: store.accounts, hidden: hidden) ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(action.title, role: .destructive) { perform(action) }
            Button("取消", role: .cancel) {}
        }
    }

    private func header(_ account: LedgerAccount, balance: Decimal) -> some View {
        Section {
            HStack(spacing: 12) {
                AssetKindIcon(kind: account.kind)
                VStack(alignment: .leading, spacing: 6) {
                    Text(AssetKind.appearance(account.kind).title).font(.subheadline.weight(.medium))
                        .ledgerReplacement(account.kind)
                    AssetAmount(balance: balance, hidden: hidden,
                                font: .system(.title, design: .rounded, weight: .bold))
                        .accessibilityIdentifier("account.balance")
                    Text(account.included ? "计入\(store.assetScope)总额" : "不计入\(store.assetScope)总额")
                        .font(.caption)
                        .ledgerReplacement(account.included)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .foregroundStyle(LedgerStyle.ink)
            .ledgerHero(.lilac, raised: false)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            if !account.archived && store.allows(.write) {
                AssetActionStrip {
                    AssetShortcut(title: "调整余额", symbol: "slider.horizontal.3",
                                  id: "account.adjust", compact: true) {
                        editor = .adjustment(account, balance)
                    }
                    if store.accounts.contains(where: { !$0.archived && $0.id != id }) {
                        AssetShortcut(title: "转账还款", symbol: "arrow.left.arrow.right",
                                      id: "account.transfer", compact: true) {
                            editor = .transfer(account)
                        }
                    }
                }
            }
        }
        .ledgerMotion(.reveal, value: account.archived)
    }

    private func actions(_ account: LedgerAccount, balance: Decimal, canDelete: Bool) -> some View {
        Section {
            let row = typeSize.ledgerRow(spacing: 8)
            row {
                Button("编辑账户") { editor = .edit(account) }
                    .accessibilityIdentifier("account.edit")
                Button(account.archived ? "恢复账户" : "归档账户") {
                    if account.archived { perform(.archive(account)) }
                    else { pending = .archive(account) }
                }
                .ledgerReplacement(account.archived)
                .accessibilityIdentifier(account.archived ? "account.restore" : "account.archive")
                Button("删除账户", role: .destructive) { pending = .delete(account) }
                    .disabled(!canDelete)
                    .accessibilityIdentifier("account.delete")
            }
            .buttonStyle(AccountCommand())
            .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
        } footer: {
            if !canDelete {
                Text(account.archived ? "账户已归档，保留历史明细和计入设置。" : "有关联记录，无法删除。归档会保留历史明细和计入设置。")
                    .ledgerReplacement(account.archived)
            } else if balance != 0 {
                Text("删除账户也会移除期初余额。")
            }
        }
        .listRowBackground(LedgerRowBackground())
    }

    private func row(_ item: AssetActivity) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let row = typeSize.ledgerRow(spacing: 8)
            row {
                Text(item.title).font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                let sign = item.amount > 0 ? "+" : "−"
                Text(hidden ? "••••••" : sign + LedgerMoney.display(abs(item.amount)))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(item.amount > 0 && !hidden ? LedgerStyle.accent : LedgerStyle.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .ledgerNumber(hidden ? nil : item.amount)
                    .layoutPriority(1)
            }
            HStack {
                Text(item.caption).font(.subheadline).foregroundStyle(.secondary)
                if store.allows(.write), let movement = item.movement {
                    Spacer()
                    Button("撤销") { pending = .undo(movement) }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("movement.undo." + movement.id)
                }
            }
        }
        .foregroundStyle(LedgerStyle.ink)
        .padding(.vertical, 3)
    }

    private func perform(_ action: AssetAction) {
        Task {
            await store.runSaving {
                switch action {
                case .archive(var account):
                    account.archived.toggle()
                    guard try await store.saveAccount(account) else {
                        throw Failure("家人已修改账户，已同步最新设置。")
                    }
                case .delete(let account):
                    if try await store.saveAccount(account, deleting: true) { dismiss() }
                case .undo(let movement):
                    try await store.undoMovement(movement)
                }
            }
        }
    }
}

// 转账前后净资产常常不变。只给刚核实的这笔回执，撤销仍需核对两端变动。
struct AssetReceipt: View {
    @EnvironmentObject private var store: Store
    @Binding var movement: LedgerMovement?
    let hidden: Bool
    @State private var confirming = false

    var body: some View {
        // 回执独立进出，撤销成功或同步移除原记录时收回操作入口。
        let current = movement.flatMap { store.movements.contains($0) ? $0 : nil }
        VStack(spacing: 0) {
            if let current {
                receipt(current)
                    .transition(.ledgerReveal)
            }
        }
        .ledgerMotion(.reveal, value: current?.id)
    }

    private func receipt(_ item: LedgerMovement) -> some View {
        let message = item.kind == "transfer" ? "已记录转账" : "已调整余额"
        return HStack(spacing: 14) {
            Label(message, systemImage: "checkmark.circle.fill")
                .ledgerReplacement(item.kind)
                .accessibilityIdentifier("movement.saved")
            Button { confirming = true } label: {
                Text("撤销").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .ledgerPress()
            .disabled(store.busy)
            .accessibilityIdentifier("movement.undoLast")
            .confirmationDialog(AssetBalance.undoMessage(for: item, accounts: store.accounts, hidden: hidden),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button("确认撤销", role: .destructive) {
                    Task {
                        await store.runSaving {
                            try await store.undoMovement(item)
                            if movement == item { movement = nil }
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(LedgerStyle.onAccent)
        .padding(.horizontal, 18)
        .background { LedgerKey(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
        .padding(.bottom, 8)
        .task(id: item.id) { AccessibilityNotification.Announcement(message).post() }
        .task(id: confirming ? nil : item.id) {
            guard !confirming else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if movement == item && !confirming { movement = nil }
        }
    }
}

// 详情与编辑页共用失效状态，避免继续操作旧账户或朗读旧金额。
struct RemovedAsset: View {
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var backFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            LedgerEmptyState(symbol: "wallet.pass", title: "账户已移除", message: "请返回列表查看其他账户。")
            Button("返回列表") { dismiss() }
                .ledgerPrimaryButton()
                .accessibilityIdentifier("account.removed.back")
                .accessibilityFocused($backFocused)
        }
        .padding(18)
        .onAppear { backFocused = true }
    }
}

private struct AccountCommand: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(configuration.role == .destructive ? LedgerStyle.coral : LedgerStyle.accent)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.45)
            .ledgerMotion(.feedback, value: enabled)
            .ledgerPressed(configuration.isPressed)
    }
}

private enum AssetAction {
    case archive(LedgerAccount), delete(LedgerAccount), undo(LedgerMovement)

    var title: String {
        switch self {
        case .archive: return "确认归档"
        case .delete: return "确认删除"
        case .undo: return "确认撤销"
        }
    }

    func message(accounts: [LedgerAccount], hidden: Bool) -> String {
        switch self {
        case .archive(let account):
            return "归档「\(account.name)」？全家将暂停使用此账户，历史和计入设置不变，随时可恢复。"
        case .delete(let account):
            var message = "永久删除「\(account.name)」？"
            if account.opening != 0 {
                let direction = account.opening < 0 ? "期初欠款" : "期初余额"
                let amount = hidden ? "" : " " + LedgerMoney.display(abs(Decimal(account.opening))) + " "
                message += direction + amount + "也会删除。"
            }
            return message + "此操作无法撤销。"
        case .undo(let movement):
            return AssetBalance.undoMessage(for: movement, accounts: accounts, hidden: hidden)
        }
    }
}
