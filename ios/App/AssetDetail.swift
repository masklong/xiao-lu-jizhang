import SwiftUI

struct AssetDetail: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @Binding var hidden: Bool
    @State private var editor: AssetPanel?
    @State private var pending: AssetAction?

    var body: some View {
        let account = store.accounts.first { $0.id == id }
        List {
            if let account {
                let history = AssetActivity.history(for: account, entries: store.allEntries, movements: store.movements,
                                                    books: store.books, accounts: store.accounts)
                let balance = history.reduce(Decimal(account.opening)) { $0 + $1.amount }
                header(account, balance: balance)
                actions(account, balance: balance, canDelete: history.isEmpty)
                Section("余额变动 · 所有账本") {
                    ForEach(history) { item in
                        row(item)
                    }
                    LabeledContent("期初余额") {
                        AssetAmount(balance: Decimal(account.opening), hidden: hidden)
                    }
                    .foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView("账户已删除", systemImage: "wallet.pass.fill")
            }
        }
        .scrollContentBackground(.hidden)
        .background(LedgerStyle.paper)
        .navigationTitle(account?.name ?? "账户详情")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                AssetVisibilityButton(hidden: $hidden)
            }
        }
        .refreshable { await store.refresh() }
        .sheet(item: $editor) { AssetSheet(panel: $0, hidden: $hidden) }
        .confirmationDialog(pending?.message ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(action.title, role: .destructive) { perform(action) }
            Button("取消", role: .cancel) {}
        }
    }

    private func header(_ account: LedgerAccount, balance: Decimal) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(AssetKind.title(account.kind), systemImage: AssetKind.symbol(account.kind))
                    .foregroundStyle(LedgerStyle.honey)
                AssetAmount(balance: balance, hidden: hidden)
                    .accessibilityIdentifier("account.balance")
                Text(account.included ? "计入家庭总额" : "不计入家庭总额")
                    .font(.caption)
            }
            .padding(.vertical, 8)
            .foregroundStyle(.white)
            .listRowBackground(LedgerStyle.forest)
            if !account.archived {
                HStack {
                    Button("调整余额") { editor = .adjustment(account, balance) }
                        .accessibilityIdentifier("account.adjust")
                    Spacer()
                    Button("转账还款") { editor = .transfer(account) }
                        .disabled(!store.accounts.contains { !$0.archived && $0.id != id })
                        .accessibilityIdentifier("account.transfer")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func actions(_ account: LedgerAccount, balance: Decimal, canDelete: Bool) -> some View {
        Section {
            Button("编辑账户") { editor = .edit(account) }
                .accessibilityIdentifier("account.edit")
            Button(account.archived ? "恢复账户" : "归档账户") { pending = .archive(account) }
                .accessibilityIdentifier(account.archived ? "account.restore" : "account.archive")
            Button("删除账户", role: .destructive) { pending = .delete(account) }
                .disabled(!canDelete)
                .accessibilityIdentifier("account.delete")
        } footer: {
            if !canDelete {
                Text("关联收支或余额变动的账户不能删除。归档后保留历史和计入总额设置。")
            } else if balance != 0 {
                Text("删除账户也会移除期初余额。")
            }
        }
    }

    private func row(_ item: AssetActivity) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.title).font(.headline)
                Spacer()
                let sign = item.amount > 0 ? "+" : "−"
                Text(hidden ? "••••••" : sign + LedgerMoney.display(abs(item.amount)))
                    .font(.headline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .layoutPriority(1)
            }
            HStack {
                Text(item.caption).font(.subheadline).foregroundStyle(.secondary)
                if let movement = item.movement {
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
            await store.run {
                switch action {
                case .archive(var account):
                    account.archived.toggle()
                    try await store.saveAccount(account)
                case .delete(let account):
                    try await store.deleteAccount(account)
                    dismiss()
                case .undo(let movement):
                    try await store.deleteMovement(movement)
                }
            }
        }
    }
}

private enum AssetAction {
    case archive(LedgerAccount), delete(LedgerAccount), undo(LedgerMovement)

    var title: String {
        switch self {
        case .archive(let account): return account.archived ? "确认恢复" : "确认归档"
        case .delete: return "确认删除"
        case .undo: return "确认撤销"
        }
    }

    var message: String {
        switch self {
        case .archive(let account):
            return account.archived ? "恢复后，家人可继续使用此账户记账。" : "归档后暂停新增记账，保留历史和计入总额设置。"
        case .delete:
            return "永久删除此账户及其期初余额？此操作无法撤销。"
        case .undo(let movement):
            return movement.kind == "transfer" ? "撤销转账会同时更新两个账户的余额。" : "撤销这次余额调整？"
        }
    }
}
