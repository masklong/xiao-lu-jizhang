import SwiftUI

// 只从用户已经进入的云端空间复制，预览阶段服务端仅收到原空间的常规读取请求。
struct BookCopyView: View {
    @EnvironmentObject private var store: Store
    @State private var books: [LedgerBook] = []
    @State private var preview: CopyPreview?
    @State private var pending: CopyReceipt?
    @State private var completed: CopyReceipt?
    @State private var confirm = false
    @State private var notice: String?
    @State private var showAmounts = false
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var hidden = false

    var body: some View {
        List {
            Section("目标空间") {
                Label(store.family?.profile?.title ?? (store.session?.name ?? "") + "的个人空间",
                      systemImage: store.shared ? "person.2.fill" : "person.fill")
                Text(store.session?.base.deletingLastPathComponent().absoluteString ?? "").font(.footnote)
                Text(store.shared ? "当前及以后获得财务权限的家庭成员可查看副本。切换目标请返回设置选择其他空间。" :
                        "仅当前个人账号可见。切换目标请返回设置选择其他空间。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .listRowBackground(LedgerRowBackground(tone: .blue))
            if let completed {
                Section {
                    Label("复制完成，已保留本机原件", systemImage: "checkmark.circle.fill")
                    Text("已核对 \(completed.entries) 笔流水、\(completed.accounts) 个账户、\(completed.budgets) 项预算。")
                    Text("批次 " + completed.id).font(.footnote.monospaced())
                }
                .listRowBackground(LedgerRowBackground(tone: .mint))
            } else if let pending {
                Section("上次复制尚未确认") {
                    Text("批次 " + pending.id).font(.footnote.monospaced())
                    Button("核对复制结果") { Task { await check(pending) } }
                }
            } else if let preview {
                summary(preview)
            } else {
                Section {
                    ForEach(books) { book in
                        Button {
                            Task {
                                await store.run {
                                    notice = nil
                                    preview = try await store.previewCopy(book.id)
                                }
                            }
                        } label: {
                            Label(book.name + (book.archived ? "（已归档）" : ""), systemImage: book.icon)
                        }
                        .accessibilityIdentifier("copy.source")
                    }
                    if books.isEmpty && !store.busy { Button("重新读取") { Task { await load() } } }
                } header: {
                    Text("选择本机源账本")
                } footer: {
                    Text("点选后仅在本机预览。确认前不上传，每本在此空间只能复制一次，复制后两份账本独立保存。")
                }
                .listRowBackground(LedgerRowBackground())
            }
            if let notice { Text(notice).foregroundStyle(LedgerStyle.secondary) }
        }
        .navigationTitle("复制本机账本")
        .scrollContentBackground(.hidden).ledgerScene()
        .disabled(store.busy).navigationBarBackButtonHidden(store.saving)
        .task {
            await Task.yield()
            if !Task.isCancelled { await load() }
        }
        .onChange(of: hidden) { _, _ in showAmounts = false }
        .confirmationDialog("确认上传到「" + (preview?.target ?? "") + "」？", isPresented: $confirm,
                            titleVisibility: .visible, presenting: preview) { item in
            Button("确认上传并复制") { Task { await submit(item) } }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("副本包含真实金额和备注。保留本机账本，后续修改互不同步。")
        }
    }

    @ViewBuilder private func summary(_ item: CopyPreview) -> some View {
        let receipt = item.payload.expected
        let splits = item.payload.entries.filter { $0.splits != nil }.count
        Section("新账本 · " + item.payload.book.name) {
            LabeledContent("流水", value: "\(receipt.entries) 笔，含 \(splits) 笔拆分")
            LabeledContent("收入", value: amount(receipt.income))
            LabeledContent("支出", value: amount(receipt.expense))
            if hidden { Button(showAmounts ? "隐藏金额" : "查看本次金额") { showAmounts.toggle() } }
            DisclosureGroup("预算 · \(receipt.budgets) 项") {
                ForEach(item.payload.budgets) { budget in
                    let category = budget.category.isEmpty ? "总预算" : budget.category
                    LabeledContent(budget.period + " · " + category, value: amount(budget.amount))
                }
            }
            DisclosureGroup("关联账户 · \(receipt.accounts)") {
                ForEach(item.accountMapping, id: \.self) { Text($0) }
            }
            DisclosureGroup("分类和类型 · \(item.categories.count)") {
                ForEach(item.categories, id: \.self) { Text($0) }
            }
        }.listRowBackground(LedgerRowBackground())
        Section("冲突和范围") {
            ForEach(item.conflicts, id: \.self) { Text($0) }
            if item.conflicts.isEmpty { Text("未发现同名冲突，提交时再次校验。") }
            Text("副本新建为可用账本，关联账户按零期初新建。只带选中账本的流水、拆分、预算及所需分类，作者改为当前成员。")
            Text("不复制账户原余额、\(item.movements) 笔转账调账、分类图标、\(item.plans) 个计划和办理历史。\(item.linked) 笔关联流水将作为普通收支。")
        }
        .font(.subheadline).listRowBackground(LedgerRowBackground(tone: .honey))
        Button("复制到「" + item.target + "」") { confirm = true }
            .accessibilityIdentifier("copy.confirm")
        Button("取消复制", role: .cancel) { preview = nil; showAmounts = false }
            .accessibilityIdentifier("copy.cancel")
    }

    private func amount(_ value: Int) -> String {
        hidden && !showAmounts ? "••••" : LedgerMoney.display(Decimal(value))
    }

    private func load() async {
        await store.run {
            pending = try await store.pendingCopy()
            if pending == nil { books = try await store.sourceForCopy().value.books }
        }
    }

    private func check(_ marker: CopyReceipt) async {
        await store.run {
            completed = try await store.checkCopy(marker)
            pending = nil
            if completed == nil {
                notice = "暂未查到已提交批次，请重新预览。相同源账本在此空间只能复制一次。"
                books = try await store.sourceForCopy().value.books
            } else {
                try await store.syncWorkspace()
            }
        }
    }

    private func submit(_ item: CopyPreview) async {
        await store.runSaving {
            preview = nil
            showAmounts = false
            do {
                completed = try await store.confirmCopy(item)
            } catch {
                if store.visit.id == item.visit { pending = try await store.pendingCopy() }
                throw error
            }
            try await store.syncWorkspace()
        }
    }
}
