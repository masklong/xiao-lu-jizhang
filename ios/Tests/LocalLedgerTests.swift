import XCTest
import SQLite3
import UserNotifications
@testable import FamilyLedger

// 每例使用独立 Application Support 子目录和偏好，注入的 HTTP 传输拒绝任何本机请求。
@MainActor
final class LocalLedgerTests: XCTestCase {
    private let directory = URL.applicationSupportDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = UUID().uuidString
    private var wireCount = 0
    private let date = "2026-02-28"

    override func setUp() async throws {
        try await super.setUp()
        let folder = directory
        let name = suite
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: name)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        }
    }

    private func spaces(failAt point: LocalCheckpoint? = nil) throws -> SpaceStore {
        let local = LocalLedgerRepository(directory: directory) { step in
            if step == point { throw LocalIssue("模拟写入中断") }
        }
        return SpaceStore(preferences: try XCTUnwrap(UserDefaults(suiteName: suite)), local: local)
    }

    private func open(failAt point: LocalCheckpoint? = nil) async throws -> Store {
        let store = Store(spaces: try spaces(failAt: point), load: { nil }, save: { _ in XCTFail("不应写钥匙串") }) { _ in
            self.wireCount += 1
            throw URLError(.notConnectedToInternet)
        }
        if !store.isLocal { try await store.useLocal() }
        try await store.syncWorkspace()
        XCTAssertNil(store.session)
        return store
    }

    private func rejected(_ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await operation()
            XCTFail("应拒绝操作", file: file, line: line)
        } catch is LocalIssue {
        } catch {
            XCTFail("未转换为可恢复的本机错误：\(type(of: error))", file: file, line: line)
        }
    }

    func testProtectedStorageRequiresUnlockAndRetriesWithoutDuplicates() async throws {
        var unlocked = false
        let local = LocalLedgerRepository(directory: directory)
        let selection = SpaceStore(preferences: try XCTUnwrap(UserDefaults(suiteName: suite)), local: local,
                                   available: { unlocked })
        let store = Store(spaces: selection, load: { nil }, save: { _ in XCTFail() }) { _ in
            XCTFail("本机操作不能发出请求")
            throw URLError(.notConnectedToInternet)
        }
        await rejected { try await store.useLocal() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        unlocked = true
        try await store.useLocal()
        try await store.syncWorkspace()
        let file = try await local.file(for: local.activeID())
        for url in [directory, file] {
            XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
        let account = LedgerAccount(name: "零钱", kind: "cash", opening: 1200)
        let snapshot = store.snapshot
        unlocked = false
        await rejected { try await store.write(account) }
        await rejected { try await store.syncWorkspace() }
        XCTAssertTrue(store.snapshot === snapshot)
        XCTAssertTrue(store.refreshFailed)
        unlocked = true
        try await store.syncWorkspace()
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertFalse(store.refreshFailed)
        try await store.write(account)
        let reopened = try await open()
        XCTAssertEqual(reopened.accounts.map(\.id), [account.id])
    }

    func testCredentialFailureDoesNotBlockLocalOrForgetLastSpace() async throws {
        let original = try await open()
        let restored = Store(spaces: try spaces(), load: { throw Failure("钥匙串暂时不可读") },
                             save: { _ in XCTFail("不能清除原有凭据") }) { _ in
            XCTFail("本机无需登录")
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertNil(restored.error)
        try await restored.syncWorkspace()
        XCTAssertEqual(restored.workspace, original.workspace)
        restored.useCloud()
        XCTAssertEqual(restored.error, "钥匙串暂时不可读")
        XCTAssertFalse(restored.hasSpace)
        XCTAssertTrue(try spaces().isLocal)
    }

    func testDeviceFileProtection() async throws {
        let store = try await open()
        let local = store.spaces.local
        let file = try await local.file(for: local.activeID())
        for url in [directory, file, directory.appendingPathComponent("current")] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #if targetEnvironment(simulator)
            try XCTSkipIf(attributes[.protectionKey] == nil, "模拟器未提供文件保护等级，需在有设备密码的真机复验")
            #endif
            let level = try XCTUnwrap(attributes[.protectionKey] as? FileProtectionType)
            XCTAssertEqual(level, .complete)
        }
    }

    func testOfflineLifecycleSplitBudgetAndOrdering() async throws {
        let store = try await open()
        XCTAssertEqual(store.books.count, 1)
        let primary = try XCTUnwrap(store.currentBook)
        XCTAssertTrue(primary.primary)
        let account = LedgerAccount(name: "现金", kind: "cash", opening: 0)
        try await store.write(account)
        let income = Entry(id: UUID().uuidString, amount: 10000, kind: "income", category: "工资",
                           date: date, note: "收入", bookId: primary.id, accountId: account.id)
        try await store.write(income)
        try await store.write(income)
        XCTAssertEqual(store.assetSummary.balances[account.id], 10000)
        let month = try XCTUnwrap(LedgerDate.date(date))
        let period = try XCTUnwrap(ReportPeriod(.month, containing: month))
        let budget = LedgerBudget(bookId: primary.id, period: "2026-02", category: "", amount: 5000)
        try await store.write(budget)
        let id = UUID().uuidString
        let spend = Entry(id: id, amount: 3000, kind: "expense", category: "餐饮",
                          date: date, note: "午餐", bookId: primary.id, accountId: account.id)
        try await store.write(spend)
        XCTAssertEqual(store.assetSummary.balances[account.id], 7000)
        XCTAssertEqual(store.monthlySummary(month).spent, 3000)
        let edit = Entry(id: id, amount: 2500, kind: "expense", category: "餐饮", date: date,
                         note: "修改", revision: 1, bookId: primary.id, accountId: account.id)
        try await store.write(edit)
        XCTAssertEqual(store.assetSummary.balances[account.id], 7500)
        let updated = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(updated.revision, 2)
        await rejected { try await store.write(edit) }
        try await store.write(updated, deleting: true)
        XCTAssertEqual(store.assetSummary.balances[account.id], 10000)
        XCTAssertEqual(store.monthlySummary(month).spent, 0)
        XCTAssertEqual(BudgetSummary(entries: store.entries, budgets: store.budgets, bookID: primary.id, period: period).total?.spent, 0)
        await rejected { try await store.write(spend) }
        await rejected { try await store.write(primary, deleting: true) }
        let parts = [EntrySplit(category: "餐饮", amount: 1000), EntrySplit(category: "交通", amount: 2000)]
        var split = Entry(id: UUID().uuidString, amount: 3000, kind: "expense", category: "餐饮",
                          date: date, note: "出行", bookId: primary.id, accountId: account.id)
        split.splits = parts
        try await store.write(split)
        let total = try XCTUnwrap(store.budgets.first)
        let source = BudgetAllocation(total: total, categories: [], choices: ["餐饮", "交通"])
        try await store.allocate(source, parts: parts)
        let usage = BudgetSummary(entries: store.entries, budgets: store.budgets, bookID: primary.id, period: period)
        XCTAssertEqual(usage.total?.spent, 3000)
        XCTAssertEqual(usage.categories.first { $0.budget.category == "交通" }?.spent, 2000)
        try await store.copyBudgets(bookId: primary.id, sourcePeriod: "2026-02", period: "2026-03")
        XCTAssertEqual(store.budgets.count, 6)
        let other = LedgerBook(name: "旅行", icon: "airplane")
        try await store.write(other)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(store.assetSummary.balances[account.id], 7000)
        let reopened = try await open()
        XCTAssertEqual(reopened.currentBook?.id, other.id)
        reopened.selectBook(primary.id)
        XCTAssertEqual(reopened.entries.map(\.id), [split.id, income.id])
        XCTAssertEqual(reopened.entries.first?.splits, parts)
        XCTAssertEqual(reopened.monthlySummary(month).days(matching: "出行").count, 1)
        XCTAssertEqual(reopened.workspace, store.workspace)
        XCTAssertEqual(wireCount, 0)
    }

    func testTransferAdjustmentAndWriteRollback() async throws {
        let store = try await open()
        let a = LedgerAccount(name: "甲", kind: "cash", opening: 7000)
        let b = LedgerAccount(name: "乙", kind: "bank", opening: 500)
        try await store.write(a)
        try await store.write(b)
        let transfer = LedgerMovement(kind: "transfer", accountId: a.id, toAccountId: b.id, amount: 2000, date: date, note: "")
        for step in [LocalCheckpoint.movement, .beforeCommit] {
            let interrupted = try await open(failAt: step)
            await rejected { try await interrupted.write(transfer) }
            XCTAssertEqual(interrupted.assetSummary.balances[a.id], 7000)
            let disk = try await open()
            XCTAssertTrue(disk.movements.isEmpty)
            XCTAssertEqual(disk.assetSummary.balances[b.id], 500)
            XCTAssertEqual(disk.snapshot?.version, store.snapshot?.version)
        }
        try await store.write(transfer)
        try await store.write(transfer)
        XCTAssertEqual(store.assetSummary.balances, [a.id: 5000, b.id: 2500])
        var adjustment = LedgerMovement(kind: "adjustment", accountId: b.id, amount: -400, date: date, note: "", expectedBalance: 500)
        await rejected { try await store.write(adjustment) }
        adjustment.expectedBalance = 2500
        try await store.write(adjustment)
        XCTAssertEqual(store.assetSummary.balances[b.id], 2100)
        try await store.undoMovement(try XCTUnwrap(store.movements.first))
        XCTAssertEqual(store.assetSummary.balances[b.id], 2500)
        let saved = try XCTUnwrap(store.accounts.first)
        await rejected { try await store.write(saved, deleting: true) }
        XCTAssertEqual(wireCount, 0)
    }

    func testPlanPaymentUndoAndReuse() async throws {
        let store = try await open()
        let book = try XCTUnwrap(store.currentBook)
        try await store.changeCatalog(scope: "expense", previous: "", path: "居家 / 电费", artwork: CatalogArtwork("star.fill"))
        let id = UUID().uuidString.lowercased()
        let expense = TodoExpense(bookId: book.id, category: "居家 / 电费", amount: 1234)
        let spec = TodoSpec(title: "电费", start: "2026-01-31", unit: .month, minute: 600, advance: 1, expense: expense)
        try await store.submitTodo(TodoCommand(action: .create, id: id, spec: spec), revision: 0)
        let payment = TodoCommand(action: .record, id: id, due: date, expense: expense, date: date)
        let interrupted = try await open(failAt: .payment)
        await rejected { try await interrupted.submitTodo(payment, revision: 1) }
        let disk = try await open()
        XCTAssertTrue(disk.entries.isEmpty)
        XCTAssertTrue(disk.todos.results.isEmpty)
        try await store.submitTodo(payment, revision: 1)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.amount, 1234)
        await rejected { try await store.submitTodo(payment, revision: 1) }
        let entry = try XCTUnwrap(store.entries.first)
        let undo = TodoCommand(action: .undo, id: id, due: date, original: payment.request, entryId: entry.id,
                               entryRevision: 1, removeEntry: false)
        try await store.submitTodo(undo, revision: 1)
        let reuse = TodoCommand(action: .reuse, id: id, due: date, entryId: entry.id, entryRevision: 1)
        try await store.submitTodo(reuse, revision: 2)
        XCTAssertEqual(store.entries.count, 1)
        let reopened = try await open()
        XCTAssertEqual(reopened.todos.results.first?.entryId, entry.id)
        XCTAssertEqual(reopened.workspace, store.workspace)
        XCTAssertEqual(wireCount, 0)
    }
}

extension LocalLedgerTests {
    func testAuthenticatedRestoreKeepsOriginalUntilReadback() async throws {
        let store = try await open()
        let local = store.spaces.local
        let book = try XCTUnwrap(store.currentBook)
        let password = UUID().uuidString
        let spec = TodoSpec(title: "话费", start: date, unit: .month,
                            expense: TodoExpense(bookId: book.id, category: "居家", amount: 2300))
        let id = UUID().uuidString.lowercased()
        try await store.submitTodo(TodoCommand(action: .create, id: id, spec: spec), revision: 0)
        try await store.submitTodo(TodoCommand(action: .record, id: id, due: date, expense: spec.expense, date: date), revision: 1)
        try await store.changeCatalog(scope: "expense", previous: "交通", path: "交通", artwork: CatalogArtwork("star.fill"))
        let before = try XCTUnwrap(store.workspace)
        let file = try await local.backup(password: password)
        let second = try await local.backup(password: password)
        XCTAssertNotEqual(file, second)
        XCTAssertNil(file.range(of: Data(id.utf8)))
        try await store.write(LedgerBook(name: "保留原库", icon: "book"))
        let current = try await local.activeID()
        let broken = try spaces(failAt: .beforeActivation).local
        await rejected { try await local.restore(file, password: UUID().uuidString) }
        await rejected { try await local.restore(file.dropLast(), password: password) }
        var invalid = try await local.records()
        invalid.retired.removeAll { $0.resource == "requests" }
        let missingLinks = try LocalBackup.seal(invalid, password: password)
        await rejected { try await local.restore(missingLinks, password: password) }
        await rejected { try await broken.restore(file, password: password) }
        let unchanged = try await local.activeID()
        XCTAssertEqual(unchanged, current)
        let disk = try await open()
        XCTAssertEqual(disk.workspace, store.workspace)
        let previousVisit = store.visit
        try await store.restoreLocal(file, password: password)
        XCTAssertNotEqual(store.visit, previousVisit)
        XCTAssertNil(store.snapshot)
        try await store.syncWorkspace()
        XCTAssertEqual(store.workspace, before)
        XCTAssertEqual(store.todos.results.first?.entryId, store.entries.first?.id)
        // 将密文落盘后走文件选择器相同的有界读取路径，模拟新安装和损坏库恢复。
        let export = directory.appendingPathComponent("backup.xiaolu")
        try file.write(to: export, options: [.atomic, .completeFileProtection])
        let imported = try await BackupDocument.read(export)
        XCTAssertEqual(imported, file)
        let destination = directory.appendingPathComponent("another-install")
        let other = LocalLedgerRepository(directory: destination)
        defer { try? FileManager.default.removeItem(at: destination) }
        try await other.restore(imported, password: password)
        let copied = try await other.records()
        XCTAssertEqual(copied.workspace, before)
        let damaged = try await other.file(for: other.activeID())
        try Data("broken".utf8).write(to: damaged)
        await rejected { _ = try await other.backup(password: password) }
        try await other.restore(imported, password: password)
        let recovered = try await other.records()
        XCTAssertEqual(recovered, copied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: damaged.path))
        XCTAssertEqual(wireCount, 0)
    }

    // 独立 SQLite 连接验证迁移事务，旧版本保有业务数据，缺少 v2 新增的索引。
    private func sql(_ file: URL, _ statement: String) throws -> Int {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              sqlite3_exec(connection, statement, nil, nil, nil) == SQLITE_OK else { throw LocalIssue.damaged }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(connection, "PRAGMA user_version", -1, &query, nil) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { throw LocalIssue.damaged }
        return Int(sqlite3_column_int(query, 0))
    }

    func testMigrationRollbackUnknownAndDamagedDatabase() async throws {
        let store = try await open()
        let local = store.spaces.local
        let book = try XCTUnwrap(store.currentBook)
        let parts = [EntrySplit(category: "交通", amount: 2000), EntrySplit(category: "餐饮", amount: 1000)]
        try await store.write(Entry(id: UUID().uuidString, amount: 3000, kind: "expense", category: "交通",
                                    date: date, note: "", bookId: book.id, splits: parts))
        let url = try await local.file(for: local.activeID())
        let names = ["entries_uuid", "movements_uuid", "budgets_uuid", "books_uuid", "accounts_uuid", "plans_uuid",
                     "entry_account", "entry_book", "movement_from", "movement_to"]
        let downgrade = names.map { "DROP INDEX " + $0 + ";" }.joined() + "PRAGMA user_version=1"
        XCTAssertEqual(try sql(url, downgrade), 1)
        await rejected { _ = try await self.open(failAt: .migration) }
        XCTAssertEqual(try sql(url, "SELECT 1"), 1)
        let upgraded = try await open()
        XCTAssertEqual(upgraded.workspace, store.workspace)
        XCTAssertEqual(try sql(url, "SELECT 1"), 2)
        XCTAssertEqual(try sql(url, "PRAGMA user_version=99"), 99)
        await rejected { _ = try await self.open() }
        XCTAssertEqual(try sql(url, "SELECT 1"), 99)
        for bytes in [Data("broken".utf8), Data()] {
            try bytes.write(to: url)
            await rejected { _ = try await self.open() }
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        try FileManager.default.removeItem(at: url)
        await rejected { _ = try await self.open() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // 仅限已授权的临时模拟器。直接向通知中心查询，核对登出清理与本机隐私。
    func testLocalNotificationSurvivesCloudLogout() async throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LEDGER_LIVE_REMINDER_TEST"] == "queues",
                          "需在独立模拟器显式开启系统队列验收")
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        XCTAssertEqual(settings.authorizationStatus, .authorized)
        let store = try await open()
        let due = LedgerDate.key(Date().addingTimeInterval(2 * 86400))
        let spec = TodoSpec(title: "仅本机可见", start: due, minute: 540, advance: 0)
        let id = UUID().uuidString.lowercased()
        try await store.submitTodo(TodoCommand(action: .create, id: id, spec: spec), revision: 0)
        let scheduler = TodoReminders.shared
        await scheduler.update(store.todos, space: store.reminderSpace, visit: store.visit.id).value
        let localID = "todo/local/" + id + "/" + due
        let cloudID = "todo/home/" + id + "/" + due
        // 两个空间使用相同的计划标识，也必须保留独立的系统请求。
        let other = TodoPlan(id: id, revision: 1, spec: TodoSpec(title: "云端", start: due, minute: 600, advance: 0))
        await scheduler.update(TodoCollection(plans: [other]), space: "home", visit: UUID()).value
        let before = await center.pendingNotificationRequests()
        XCTAssertEqual(before.first { $0.identifier == localID }?.content.title, "本机待办提醒")
        XCTAssertEqual(before.first { $0.identifier == cloudID }?.content.title, "云端")
        let linked = UUID().uuidString.lowercased()
        let linkedID = "todo/" + linked + "/" + id + "/" + due
        await scheduler.update(TodoCollection(plans: [other]), space: linked, visit: UUID()).value
        let ordinary = FamilyLink(id: linked, name: "家人", family: "AABBCCDD", owner: false, permissions: [.todos])
        await scheduler.prune([ordinary]).value
        let kept = await center.pendingNotificationRequests()
        XCTAssertTrue(kept.contains { $0.identifier == linkedID })
        await scheduler.prune([]).value
        let removed = await center.pendingNotificationRequests()
        XCTAssertFalse(removed.contains { $0.identifier == linkedID })
        XCTAssertTrue(removed.contains { $0.identifier == cloudID })
        await scheduler.update(nil, space: nil).value
        let after = await center.pendingNotificationRequests()
        XCTAssertTrue(after.contains { $0.identifier == localID })
        XCTAssertFalse(after.contains { $0.identifier == cloudID })
        try await store.submitTodo(TodoCommand(action: .complete, id: id, due: due), revision: 1)
        await scheduler.update(store.todos, space: store.reminderSpace, visit: store.visit.id).value
        let completed = await center.pendingNotificationRequests()
        XCTAssertFalse(completed.contains { $0.identifier == localID })
        XCTAssertEqual(wireCount, 0)
        #else
        throw XCTSkip("仅在独立模拟器核对系统队列")
        #endif
    }

    private func testingServer() throws -> String {
        let bundle = Bundle.main
        let address = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "LedgerServer") as? String)
        try XCTSkipUnless(bundle.object(forInfoDictionaryKey: "LedgerTesting") as? String == "YES"
                          && address.hasPrefix("http://127.0.0.1:"), "仅连接隔离测试服务")
        return address
    }

    // 对两套实现分别提交同一组业务输入，核对余额、分类份额、预算和同日顺序。
    func testLocalAndRemoteUseTheSameAccountingRules() async throws {
        let address = try testingServer()
        let local = try await open()
        let remote = Store(spaces: try spaces(), load: { nil }, save: { _ in })
        remote.useCloud()
        try await remote.enter(address, "测试", nil)
        try await remote.syncWorkspace()
        let month = try XCTUnwrap(LedgerDate.date(date))
        let period = try XCTUnwrap(ReportPeriod(.month, containing: month))
        for store in [local, remote] {
            let book = try XCTUnwrap(store.currentBook)
            try await store.changeCatalog(scope: "expense", previous: "", path: "出行测试")
            try await store.changeCatalog(scope: "expense", previous: "出行测试", path: "交通 / 地铁")
            let account = LedgerAccount(name: "零钱", kind: "cash", opening: 0)
            try await store.write(account)
            let budget = LedgerBudget(bookId: book.id, period: period.key, category: "交通", amount: 5000)
            try await store.write(budget)
            try await store.write(Entry(id: UUID().uuidString.lowercased(), amount: 10000, kind: "income", category: "工资",
                                        date: date, note: "工资", bookId: book.id, accountId: account.id))
            let parts = [EntrySplit(category: "交通 / 地铁", amount: 900), EntrySplit(category: "餐饮", amount: 2100)]
            try await store.write(Entry(id: UUID().uuidString.lowercased(), amount: 3000, kind: "expense", category: parts[0].category,
                                        date: date, note: "通勤", bookId: book.id, accountId: account.id, splits: parts))
            let usage = BudgetSummary(entries: store.entries, budgets: store.budgets, bookID: book.id, period: period)
            XCTAssertEqual(usage.categories.first?.spent, 900)
            XCTAssertEqual(store.assetSummary.balances[account.id], 7000)
            XCTAssertEqual(store.monthlySummary(month).spent, 3000)
            XCTAssertEqual(store.entries.map(\.note), ["通勤", "工资"])
            XCTAssertEqual(store.entries.first?.splits, parts)
        }
        XCTAssertEqual(wireCount, 0)
    }

    func testLocalAndTwoCloudFamiliesStayIndependentThroughLogoutAndDeletion() async throws {
        let address = try testingServer()
        let marker = "本机专属-" + UUID().uuidString
        var saved: Session?
        let transport: SpaceClient.Transport = { request in
            self.wireCount += 1
            XCTAssertNil(request.httpBody?.range(of: Data(marker.utf8)))
            XCTAssertFalse(request.url?.absoluteString.contains(marker) == true)
            return try await SpaceClient.send(request)
        }
        let store = Store(spaces: try spaces(), load: { nil }, save: { saved = $0 }, transport: transport)
        try await store.useLocal()
        try await store.syncWorkspace()
        let first = try XCTUnwrap(store.currentBook)
        try await store.write(Entry(id: UUID().uuidString, amount: 100, kind: "expense", category: "交通",
                                    date: date, note: marker, bookId: first.id))
        let original = store.workspace
        store.pendingCopies["unconfirmed"] = UUID().uuidString
        store.todoState.notice = marker
        store.useCloud()
        XCTAssertNil(store.workspace)
        XCTAssertNil(store.todoState.notice)
        XCTAssertTrue(store.pendingCopies.isEmpty)
        XCTAssertEqual(wireCount, 0)
        let user = String(UUID().uuidString.prefix(10))
        let password = UUID().uuidString
        try await store.login(address, username: user, password: password, register: true)
        try await store.syncWorkspace()
        XCTAssertTrue(store.entries.isEmpty)
        let personal = try XCTUnwrap(store.currentBook)
        var familyBooks = Set<String>()
        for name in ["第一家", "第二家"] {
            try await store.linkFamily(name: name, code: nil, requestID: UUID())
            try await store.syncWorkspace()
            let family = try XCTUnwrap(store.currentBook)
            XCTAssertTrue(familyBooks.insert(family.id).inserted)
            XCTAssertTrue(store.entries.isEmpty)
            try await store.write(Entry(id: UUID().uuidString, amount: 500, kind: "expense", category: "交通",
                                        date: date, note: name, bookId: family.id))
            let count = wireCount
            try await store.useLocal()
            XCTAssertNil(store.session)
            try await store.syncWorkspace()
            XCTAssertEqual(store.workspace, original)
            await rejected { _ = try await store.response("excel", "GET") }
            let restored = Store(spaces: try spaces(), load: { saved }, save: { saved = $0 }, transport: transport)
            XCTAssertTrue(restored.isLocal)
            try await restored.syncWorkspace()
            XCTAssertEqual(restored.workspace, original)
            XCTAssertEqual(wireCount, count)
            store.useCloud()
            try await store.syncWorkspace()
            XCTAssertEqual(store.entries.map(\.note), [name])
            try store.returnToPersonal()
            try await store.syncWorkspace()
            XCTAssertEqual(store.currentBook, personal)
        }
        store.leave()
        XCTAssertNil(saved)
        try await store.login(address, username: user, password: password, register: false)
        try await store.loadFamily()
        let links = try XCTUnwrap(store.family?.links)
        XCTAssertEqual(links.count, 2)
        for link in links {
            try await store.loadFamily()
            try store.switchFamily(link)
            try await store.syncWorkspace()
            XCTAssertEqual(store.entries.map(\.note), [link.name])
            try await store.deleteAccount(confirmedVersion: store.snapshot?.version)
        }
        try await store.syncWorkspace()
        try await store.deleteAccount(confirmedVersion: store.snapshot?.version)
        XCTAssertNil(saved)
        try await store.useLocal()
        try await store.syncWorkspace()
        XCTAssertEqual(store.workspace, original)
    }
}

extension LocalLedgerTests {
    // 首次确认前核对实际 HTTP 请求。服务端完成写入后模拟断网、进程重启和回执查询。
    func testPersonalCopyAfterLostResponseAndFamilyCopy() async throws {
        let address = try testingServer()
        let local = try await open()
        let book = try XCTUnwrap(local.currentBook)
        let account = LedgerAccount(name: "零钱", kind: "cash", opening: 999)
        try await local.write(account)
        try await local.changeCatalog(scope: "expense", previous: "", path: "通勤测试")
        let marker = UUID().uuidString
        let split = [EntrySplit(category: "交通", amount: 100), EntrySplit(category: "通勤测试", amount: 300)]
        try await local.write(Entry(id: UUID().uuidString, amount: 400, kind: "expense", category: "交通",
                                    date: date, note: marker, bookId: book.id, accountId: account.id, splits: split))
        try await local.write(LedgerBudget(bookId: book.id, period: "2026-02", category: "交通", amount: 2000))
        var saved: Session?
        var uploads = 0
        var confirmed = false
        let remote = Store(spaces: try spaces(), load: { nil }, save: { saved = $0 }) { request in
            let upload = request.url?.lastPathComponent == "copies" && request.httpMethod == "POST"
            if !confirmed {
                XCTAssertNil(request.httpBody?.range(of: Data(marker.utf8)))
                XCTAssertNil(request.httpBody?.range(of: Data(book.id.utf8)))
                XCTAssertFalse(upload)
            }
            if uploads != 0 { throw URLError(.notConnectedToInternet) }
            let result = try await SpaceClient.send(request)
            if upload {
                uploads += 1
                XCTAssertEqual((result.1 as? HTTPURLResponse)?.statusCode, 200)
                throw URLError(.networkConnectionLost)
            }
            return result
        }
        remote.useCloud()
        try await remote.login(address, username: String(UUID().uuidString.prefix(12)), password: UUID().uuidString, register: true)
        let preview = try await remote.previewCopy(book.id)
        XCTAssertEqual(uploads, 0)
        XCTAssertEqual(preview.payload.expected.expense, 400)
        XCTAssertEqual(preview.payload.expected.budgets, 1)
        XCTAssertEqual(preview.payload.accounts.first?.opening, 0)
        confirmed = true
        do {
            _ = try await remote.confirmCopy(preview)
            XCTFail("断网时应保留待回查状态")
        } catch let failure as Failure {
            XCTAssertTrue(failure.interrupted)
        }
        let restored = Store(spaces: try spaces(), load: { saved }, save: { saved = $0 })
        try await restored.loadFamily()
        let pending = try await restored.pendingCopy()
        XCTAssertEqual(pending, preview.payload.expected)
        let result = try await restored.checkCopy(preview.payload.expected)
        XCTAssertEqual(result, pending)
        XCTAssertEqual(uploads, 1)
        try await restored.syncWorkspace()
        XCTAssertEqual(restored.workspace?.entries.map(\.note), [marker])
        XCTAssertEqual(restored.workspace?.entries.first?.splits, split)
        XCTAssertEqual(restored.workspace?.entries.first?.accountId, restored.accounts.first?.id)
        XCTAssertNotEqual(restored.accounts.first?.id, account.id)
        XCTAssertEqual(restored.workspace?.budgets.first?.bookId, book.id)
        XCTAssertEqual(restored.workspace?.budgets.first?.amount, 2000)
        XCTAssertTrue(restored.budgets.isEmpty)
        try await restored.linkFamily(name: "测试家庭", code: nil, requestID: UUID())
        let family = try await restored.previewCopy(book.id)
        XCTAssertNotEqual(family.payload.member, preview.payload.member)
        let receipt = try await restored.confirmCopy(family)
        XCTAssertEqual(receipt, family.payload.expected)
        try await restored.syncWorkspace()
        XCTAssertEqual(restored.workspace?.entries.map(\.note), [marker])
        let original = try await open()
        XCTAssertEqual(original.workspace, local.workspace)
    }

    // 同一个人同时保留两台设备。撤权发生在读取已完成、结果尚未交付的间隙。
    func testAccessRevocationWhileReadingAndIndependentDevice() async throws {
        let address = try testingServer()
        let host = Store(spaces: try spaces(), load: { nil }, save: { _ in })
        try await host.enter(address, "创建人", nil)
        let first = Store(spaces: try spaces(), load: { nil }, save: { _ in })
        let user = String(UUID().uuidString.prefix(12)), password = UUID().uuidString
        try await first.login(address, username: user, password: password, register: true)
        var narrow = false
        var paths = [String]()
        let other = Store(spaces: try spaces(), load: { nil }, save: { _ in }) { request in
            let path = try XCTUnwrap(request.url?.lastPathComponent)
            paths.append(path)
            let result = try await SpaceClient.send(request)
            if path == "workspace", narrow {
                narrow = false
                try await host.loadFamily()
                let member = try XCTUnwrap(host.family?.members.first { !$0.owner })
                var change = Store.FamilyChange(try XCTUnwrap(host.family?.profile), member: member.id)
                change.role = .admin
                change.permissions = [.todos]
                try await host.manageFamily("permissions", change)
            }
            return result
        }
        try await other.login(address, username: user, password: password, register: false)
        try await other.linkFamily(name: "家人", code: host.session?.code, requestID: UUID())
        try await other.loadFamily()
        try await other.syncWorkspace()
        XCTAssertTrue(other.allows(.read))
        let previous = other.visit.id
        narrow = true
        do {
            try await other.syncWorkspace()
            XCTFail("权限变化后应丢弃迟到快照")
        } catch is CancellationError {}
        XCTAssertNotEqual(previous, other.visit.id)
        XCTAssertNil(other.snapshot)
        XCTAssertTrue(other.canEditProfile)
        XCTAssertFalse(other.allows(.read))
        paths.removeAll()
        try await other.syncWorkspace()
        XCTAssertTrue(paths.contains("todos"))
        XCTAssertTrue(Set(paths).isSubset(of: ["family", "todos"]))
        let devices = try await first.devices()
        XCTAssertEqual(devices.count, 2)
        try await first.revoke(try XCTUnwrap(devices.first { !$0.current }))
        do {
            try await other.loadFamily()
            XCTFail("已撤销设备不能继续访问家庭")
        } catch is Failure {}
        XCTAssertNil(other.session)
        let active = try await first.devices()
        XCTAssertEqual(active.map(\.current), [true])
    }

    // 记录整进程峰值，只用于相同构建和设备的容量比较。正确性断言不依赖机器速度。
    func testTenThousandEntriesReadWriteAndRestore() async throws {
        let store = try await open()
        let local = store.spaces.local
        let book = try XCTUnwrap(store.currentBook)
        let rows = (0..<10000).map { index in
            Entry(id: UUID().uuidString.lowercased(), amount: 100, kind: "expense", category: "交通",
                  date: date, note: "通勤" + String(index), author: "我", revision: 1, bookId: book.id)
        }
        var dataset = try await local.records()
        dataset.workspace = LedgerWorkspace(books: [book], accounts: [], entries: rows, budgets: [], movements: [],
                                            todos: dataset.workspace.todos, catalog: [], catalogIcons: [:])
        try await local.install(dataset)
        let start = Date()
        let reread = try await open()
        let read = Date()
        XCTAssertEqual(reread.entries.count, 10000)
        try await reread.write(Entry(id: UUID().uuidString, amount: 201, kind: "expense", category: "交通",
                                     date: date, note: "新增", bookId: book.id))
        let write = Date()
        let password = UUID().uuidString
        let backup = try await local.backup(password: password)
        let backed = Date()
        try await local.restore(backup, password: password)
        let restored = Date()
        let result = try await open()
        XCTAssertEqual(result.entries.reduce(0) { $0 + $1.amount }, 1000201)
        XCTAssertEqual(result.entries.count, 10001)
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        let times = [read.timeIntervalSince(start), write.timeIntervalSince(read), backed.timeIntervalSince(write),
                     restored.timeIntervalSince(backed)]
        print("LocalScale read/write/backup/restore ms", times.map { Int($0 * 1000) },
              "backup bytes", backup.count, "process peak MiB", usage.ru_maxrss / 1048576)
    }
}

extension LocalLedgerTests {
    func testOfflineAccessWindowAndKeyRotation() async throws {
        let address = try testingServer()
        let first = Store(spaces: try spaces(), load: { nil }, save: { _ in })
        let second = Store(spaces: try spaces(), load: { nil }, save: { _ in })
        let user = String(UUID().uuidString.prefix(12))
        let password = UUID().uuidString
        try await first.login(address, username: user, password: password, register: true)
        try await first.loadFamily()
        try await first.linkFamily(name: "创建人", code: nil, requestID: UUID())
        try await first.loadFamily()
        XCTAssertNotNil(first.session?.invitationText)
        XCTAssertNotNil(first.session?.recoveryCode)
        try await second.login(address, username: user, password: password, register: false)
        try await second.loadFamily()
        try second.switchFamily(try XCTUnwrap(second.family?.links?.first))
        try await second.loadFamily()
        try await second.rotateRecovery()
        try await second.rotateInvite()
        try await first.loadFamily()
        XCTAssertNil(first.session?.invitationText)
        XCTAssertNil(first.session?.recoveryCode)
        try await first.syncWorkspace()
        XCTAssertNotNil(first.snapshot)
        let previous = first.visit.id
        let reminder = "todo/" + (try XCTUnwrap(first.reminderSpace)) + "/" + UUID().uuidString + "/" + date
        let expired = ContinuousClock.now.advanced(by: .seconds(61))
        XCTAssertTrue(first.canRouteReminder(reminder))
        XCTAssertFalse(first.canRouteReminder(reminder, now: expired))
        XCTAssertTrue(first.canRouteReminder("todo/local/" + UUID().uuidString + "/" + date, now: expired))
        first.expireAccessIfNeeded(now: expired)
        XCTAssertNil(first.snapshot)
        XCTAssertNil(first.family)
        XCTAssertNotEqual(first.visit.id, previous)
        XCTAssertFalse(first.canRouteReminder(reminder))
        try await first.syncWorkspace()
        XCTAssertNotNil(first.snapshot)
        XCTAssertTrue(first.canRouteReminder(reminder))
        try first.returnToPersonal()
        try await first.loadFamily()
        let key = try await first.changeSecret(password: password, newPassword: nil)
        try await first.signOut()
        let next = UUID().uuidString
        try await first.recoverPassword(address, username: user, key: try XCTUnwrap(key), password: next)
        try await first.login(address, username: user, password: next, register: false)
        try await first.loadFamily()
        XCTAssertEqual(first.family?.links?.count, 1)
        do {
            try await second.loadFamily()
            XCTFail("重置密码后不允许继续使用原有家庭会话")
        } catch is Failure {}
        XCTAssertNil(second.session)
    }
}

extension LocalLedgerTests {
    // 受限成员接手管理权后重新领取管理码。旧管理者仍有业务能力，不能再分享旧码。
    func testTransferOwnershipChangesBothStoredSessions() async throws {
        let address = try testingServer()
        var savedHost: Session?
        var savedGuest: Session?
        let host = Store(spaces: try spaces(), load: { nil }, save: { savedHost = $0 })
        let guest = Store(spaces: try spaces(), load: { nil }, save: { savedGuest = $0 })
        for user in [host, guest] {
            try await user.login(address, username: String(UUID().uuidString.prefix(12)), password: UUID().uuidString, register: true)
            try await user.loadFamily()
        }
        try await host.linkFamily(name: "小明", code: nil, requestID: UUID())
        try await host.loadFamily()
        try await host.rotateInvite(permissions: [], revision: host.family?.profile?.revision)
        let code = try XCTUnwrap(host.session?.code)
        try await guest.linkFamily(name: "小明", code: code, requestID: UUID())
        try await guest.loadFamily()
        XCTAssertFalse(guest.allows(.read))
        let member = try XCTUnwrap(guest.family?.access?.id)
        try await host.loadFamily()
        let proposal = Store.FamilyChange(try XCTUnwrap(host.family?.profile), member: member)
        try await host.manageFamily("transfer", proposal)
        try await guest.loadFamily()
        let accepted = try XCTUnwrap(guest.family?.profile)
        XCTAssertEqual(accepted.successor, member)
        try await guest.manageFamily("accept", Store.FamilyChange(accepted))
        try await host.loadFamily()
        XCTAssertEqual(savedGuest?.link?.owner, true)
        XCTAssertEqual(savedHost?.link?.owner, false)
        XCTAssertTrue(guest.allows(.members))
        XCTAssertFalse(host.allows(.members))
        XCTAssertTrue(host.allows(.write))
        XCTAssertNil(savedHost?.invitationText)
        XCTAssertNil(savedGuest?.invitationText)
        XCTAssertNil(savedHost?.recoveryCode)
        try await guest.rotateInvite()
        try await guest.rotateRecovery()
        XCTAssertNotNil(savedGuest?.invitationText)
        XCTAssertNotNil(savedGuest?.recoveryCode)
        try guest.returnToPersonal()
        try await guest.loadFamily()
        try guest.switchFamily(try XCTUnwrap(guest.family?.links?.first))
        try await guest.loadFamily()
        XCTAssertNotNil(guest.session?.recoveryCode)
        XCTAssertNotNil(guest.session?.invitationText)
    }

    func testCopyCannotReuseChangedSourceOrVisit() async throws {
        let address = try testingServer()
        let local = try await open()
        let book = try XCTUnwrap(local.currentBook)
        var uploads = 0
        let target = Store(spaces: try spaces(), load: { nil }, save: { _ in }) { request in
            if request.url?.lastPathComponent == "copies" { uploads += 1 }
            return try await SpaceClient.send(request)
        }
        target.useCloud()
        try await target.login(address, username: String(UUID().uuidString.prefix(10)), password: UUID().uuidString, register: true)
        var preview = try await target.previewCopy(book.id)
        try await local.write(Entry(id: UUID().uuidString, amount: 10, kind: "expense", category: "交通",
                                    date: date, note: "预览后新增", bookId: book.id))
        do {
            _ = try await target.confirmCopy(preview)
            XCTFail("源库变化后必须重新核对")
        } catch is Failure {}
        preview = try await target.previewCopy(book.id)
        try await target.useLocal()
        target.useCloud()
        try await target.loadFamily()
        try await target.syncWorkspace()
        do {
            _ = try await target.confirmCopy(preview)
            XCTFail("离开再进入相同目标也要重新核对")
        } catch is Failure {}
        XCTAssertEqual(uploads, 0)
        let pending = try await target.pendingCopy()
        XCTAssertNil(pending)
    }
}
