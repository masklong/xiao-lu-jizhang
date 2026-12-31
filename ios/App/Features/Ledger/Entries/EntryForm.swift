import Foundation

// 草稿标识在整个编辑过程保持不变。切换方向只切换分类选择，不重置其他输入。
struct EntryDraft: Identifiable {
    let id = UUID()
    let entry: Entry?
    let date: Date
    let bookId: String
    var newExpense = true
    var template: Entry?

    var recordID: String { entry?.id ?? id.uuidString.lowercased() }

    // 仅复用用户明确选中的流水信息。新流水有独立身份，金额留空，归档账户不能沿用。
    static func repeating(_ item: Entry, in book: LedgerBook, accounts: [LedgerAccount], today: Date = Date()) -> Self? {
        guard !book.archived, item.bookId == book.id else { return nil }
        var template = item
        if !accounts.contains(where: { $0.id == item.accountId && !$0.archived }) {
            template.accountId = nil
        }
        return Self(entry: nil, date: today, bookId: book.id, newExpense: item.expense, template: template)
    }
}

struct EntryForm: Equatable {
    var expense: Bool
    var amount: String
    var note: String
    var date: Date
    var bookId: String
    var accountId: String?
    var splits: [EntrySplit]?
    var activeSplits: [EntrySplit]? { expense ? splits : nil }
    private var expenseCategory = LedgerCategory.expenses[0]
    private var incomeCategory = LedgerCategory.income[0]

    init(_ draft: EntryDraft) {
        let entry = draft.entry
        splits = entry?.splits
        expense = entry?.expense ?? draft.newExpense
        amount = entry.map { LedgerMoney.input($0.amount) } ?? ""
        note = entry?.note ?? draft.template?.note ?? ""
        date = draft.date
        bookId = entry?.bookId ?? draft.bookId
        accountId = entry?.accountId ?? draft.template?.accountId
        if let source = entry ?? draft.template { category = source.category }
    }

    var category: String {
        get { expense ? expenseCategory : incomeCategory }
        set {
            if expense { expenseCategory = newValue }
            else { incomeCategory = newValue }
        }
    }

    // 仅编辑原流水时可以保留未细分支出，再记一笔是新流水。
    func categoryIssue(original: Entry?, in workspace: LedgerWorkspace) -> String? {
        if let parts = activeSplits {
            let available = Set(workspace.choices("expense"))
            let previous = Set(original?.splits?.map(\.category) ?? [])
            for part in parts where !available.contains(part.category)
                || (!previous.contains(part.category) && !workspace.children(of: part.category).isEmpty) {
                return "请重新选择「" + part.category + "」的拆分分类"
            }
            if parts.reduce(0, { $0 + $1.amount }) != LedgerMoney.cents(amount) { return "总额有变，请重新分配" }
            return nil
        }
        if original?.expense == expense && original?.category == category { return nil }
        let path = ExpensePath(category)
        if !expense { return path.child == nil ? nil : "收入请选择一级分类" }
        let children = workspace.children(of: path.root)
        if path.child != nil && !children.contains(category) { return "该二级分类已移除，请重新选择" }
        if path.child == nil && !children.isEmpty { return "请选择二级分类" }
        return nil
    }

    var noteTooLong: Bool { note.trimmed.unicodeScalars.count > Entry.maxNoteLength }

    // 比较将保存的字段，忽略隐藏方向中的分类、金额补零和同一天的时分秒。
    func hasChanges(from draft: EntryDraft) -> Bool {
        if let entry = draft.entry { return record(for: draft) != entry.snapshotValue }
        let initial = EntryForm(draft)
        return !amount.trimmed.isEmpty || note.trimmed != initial.note.trimmed || expense != initial.expense
            || activeSplits != nil || category != initial.category || bookId != initial.bookId || accountId != initial.accountId
            || LedgerDate.key(date) != LedgerDate.key(initial.date)
    }

    func record(for draft: EntryDraft) -> Entry? {
        guard let cents = LedgerMoney.cents(amount), !noteTooLong else { return nil }
        let item = Entry(id: draft.recordID, amount: cents, kind: expense ? "expense" : "income", category: category,
                     date: LedgerDate.key(date), note: note.trimmed, author: nil, revision: draft.entry?.revision ?? 0,
                     bookId: bookId, accountId: accountId, splits: activeSplits)
        return item.validFields ? item : nil
    }

    // 原关联可以保留。已失效的新关联必须由用户重新选择，禁止暗中切换到主账本。
    func invalidLink(original: Entry?, in workspace: LedgerWorkspace) -> String? {
        guard let book = workspace.books.first(where: { $0.id == bookId }),
              !book.archived || book.id == original?.bookId else {
            return "所选账本已归档或删除，请重新选择账本。"
        }
        if let accountId, !workspace.accounts.contains(where: {
            $0.id == accountId && (!$0.archived || accountId == original?.accountId)
        }) {
            return "所选账户已归档或删除，请更换或取消关联。"
        }
        return nil
    }

    func impact(comparedTo original: Entry) -> String? {
        let moved = bookId != original.bookId
        let reassigned = accountId != original.accountId
        if reassigned {
            let prefix = moved ? "收支将移到所选账本，" : ""
            if accountId == nil { return prefix + "原账户余额将还原。" }
            if original.accountId == nil { return prefix + "这笔收支将计入所选账户的余额。" }
            return prefix + "原账户余额将还原，所选账户将计入这笔收支。"
        }
        guard moved else { return nil }
        if original.accountId == nil { return "收支将移到所选账本，不影响账户余额。" }
        if original.expense == expense, original.amount == LedgerMoney.cents(amount) {
            return "收支将移到所选账本，账户余额不变。"
        }
        return "收支将移到所选账本，账户余额按新收支重新计算。"
    }
}

extension Entry {
    func deletionMessage(accounts: [LedgerAccount], hidden: Bool) -> String {
        let action = expense ? "支出" : "收入"
        let value = hidden ? "（金额已隐藏）" : LedgerMoney.display(Decimal(amount))
        var message = "删除 \(date) 的\(categoryTitle)\(action)\(value)？"
        if let accountId, let account = accounts.first(where: { $0.id == accountId }) {
            message += "\n「\(account.name)」的余额将" + (expense ? "增加" : "减少") + "相应金额。"
        }
        return message + "\n删除后全家都将看不到这笔记录。"
    }
}

struct EntryChange: Identifiable {
    let id: String
    let local: String
    let latest: String

    // 只展示两边不同的可编辑字段；空值和已失效的关联明确区分。
    static func differences(form: EntryForm, latest: Entry, workspace: LedgerWorkspace) -> [Self] {
        func book(_ id: String?) -> String {
            workspace.books.first { $0.id == id }?.name ?? "账本已移除"
        }
        func account(_ id: String?) -> String {
            guard let id else { return "未关联" }
            return workspace.accounts.first { $0.id == id }?.name ?? "账户已移除"
        }

        var result: [Self] = []
        func compare(_ field: String, _ local: String, _ saved: String) {
            if local != saved { result.append(Self(id: field, local: local, latest: saved)) }
        }
        let localAmount = LedgerMoney.cents(form.amount).map { LedgerMoney.display(Decimal($0)) } ?? form.amount
        compare("金额", localAmount, LedgerMoney.display(Decimal(latest.amount)))
        compare("方向", form.expense ? "支出" : "收入", latest.expense ? "支出" : "收入")
        compare("分类", form.category, latest.category)
        func parts(_ rows: [EntrySplit]?) -> String {
            rows?.map { $0.category + " " + LedgerMoney.display(Decimal($0.amount)) }.joined(separator: "\n") ?? "未拆分"
        }
        compare("分类拆分", parts(form.activeSplits), parts(latest.splits))
        compare("日期", LedgerDate.key(form.date), latest.date)
        compare("备注", form.note.trimmed, latest.note)
        compare("账本", book(form.bookId), book(latest.bookId))
        compare("账户", account(form.accountId), account(latest.accountId))
        return result
    }
}

// 核对只读服务器快照，不能把同日同额的另一笔当作提交成功。
struct EntrySubmission: Equatable {
    let item: Entry
    let deleting: Bool
    var rejected = false
    private(set) var creationConflict = false

    enum Outcome: Equatable {
        case confirmed
        case missing
        case retired
        case unchanged
        case conflict(Entry)
        case pending(EntrySubmission)
    }

    // 只写一次。响应丢失和版本冲突先自动回读，连回读也失败才需要手动核对。
    @MainActor func submit(in store: Store, checking: () -> Void = {}) async throws -> Outcome {
        let visit = store.visit
        do {
            try await store.write(item, deleting: deleting)
            return .confirmed
        } catch let failure as Failure {
            guard visit.session != nil, visit == store.visit else { throw failure }
            if item.splits != nil, item.revision == 0, failure.status == 404 {
                throw Failure("服务暂不支持拆分，请升级记账服务后再保存")
            }
            var request = self
            request.rejected = [404, 409, 422].contains(failure.status)
            request.creationConflict = item.revision == 0 && failure.status == 409
            guard request.rejected || failure.uncertainWrite else { throw failure }
            checking()
            do {
                return try await request.check(in: store)
            } catch let error as Failure {
                guard visit == store.visit else { throw error }
                return .pending(request)
            }
        }
    }

    @MainActor func check(in store: Store) async throws -> Outcome {
        try await store.syncWorkspace()
        guard let saved = store.snapshot?.entriesByID[item.id] else {
            if creationConflict { return .retired }
            return deleting ? .confirmed : .missing
        }
        guard saved.revision != item.revision else { return .unchanged }
        // 确定被拒绝的修改，即便家人恰好录入相同内容，也不能显示本次写入成功。
        if rejected { return .conflict(saved) }
        var expected = item.snapshotValue
        expected.revision = saved.revision
        guard !deleting, saved.revision > item.revision, expected == saved.snapshotValue else {
            return .conflict(saved)
        }
        return .confirmed
    }
}
