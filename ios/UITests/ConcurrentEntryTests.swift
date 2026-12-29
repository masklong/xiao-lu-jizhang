import XCTest

@MainActor
final class ConcurrentEntryTests: XCTestCase {
    private struct Access: Decodable {
        let token: String
        let code: String
    }

    private struct Record: Decodable, Equatable {
        let id, kind, category, date, note, author: String
        let amount, revision: Int
    }

    private let app = XCUIApplication()

    // 创建者走旧版接口，另一位成员用 App 修改同一流水。仅允许连接测试脚本的本机临时服务。
    private func launchLocal() throws -> URL {
        continueAfterFailure = false
        app.launchEnvironment["LEDGER_TEST_SESSION"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let server = app.textFields["welcome.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        let address = try XCTUnwrap(server.value as? String)
        try XCTSkipUnless(address.hasPrefix("http://127.0.0.1:"), "使用 ios/test.sh 启动隔离服务")
        let base = try XCTUnwrap(URL(string: address))
        guard base.host == "127.0.0.1", base.port != nil, base.user == nil, base.password == nil else {
            throw URLError(.badURL)
        }
        return base.appendingPathComponent("api")
    }

    private func request<T: Decodable>(_ method: String, _ url: URL, token: String? = nil,
                                       body: [String: Any]? = nil, revision: Int? = nil) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = method
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 8), "未找到按钮 \(id)", file: file, line: line)
        button.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func join(_ owner: Access) {
        tap("加入家庭")
        let name = app.textFields["welcome.name"]
        name.tap()
        name.typeText("Kai")
        let invite = app.secureTextFields["welcome.invite"]
        invite.tap()
        invite.typeText(owner.code)
        tap("welcome.submit")
        XCTAssertTrue(app.buttons["book.add"].waitForExistence(timeout: 40))
    }

    private struct Workspace: Decodable {
        struct Book: Decodable { let id: String }
        struct Change: Decodable { let amount: Int }

        let books: [Book]
        let entries: [Record]
        let movements: [Change]
    }

    private func fill(_ field: String, _ value: String) {
        let input = app.textFields[field]
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap()
        input.typeText(value)
    }

    // 主账本上已有的收支和新草稿各自保留归属。家人归档后由用户重新指定。
    func testArchiveDuringEntry() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let workspace = base.appendingPathComponent("workspace")
        let accountID = UUID().uuidString
        let bookID = UUID().uuidString
        var account: [String: Any] = ["id": accountID, "name": "钱包", "kind": "cash", "opening": 10000]
        var book: [String: Any] = ["id": bookID, "name": "旅行", "icon": "airplane"]
        let _: Workspace = try await request("POST", workspace.appendingPathComponent("accounts"), token: owner.token, body: account)
        let _: Workspace = try await request("POST", workspace.appendingPathComponent("books"), token: owner.token, body: book)
        join(owner)
        tap("book.manage")
        tap("books.choose." + bookID)
        tap("book.add")
        fill("editor.amount", "12.30")
        tap("收起键盘")
        tap("editor.account")
        tap("钱包")
        book["archived"] = true
        account["archived"] = true
        let _: Workspace = try await request("PUT", workspace.appendingPathComponent("books/" + bookID),
                                             token: owner.token, body: book, revision: 1)
        let _: Workspace = try await request("PUT", workspace.appendingPathComponent("accounts/" + accountID),
                                             token: owner.token, body: account, revision: 1)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["editor.reviewLink"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        XCTAssertEqual(app.textFields["editor.amount"].value as? String, "12.30")
        tap("editor.reviewLink")
        capture("归档后保留草稿")
        tap("editor.book")
        tap("家庭账本")
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap("editor.account")
        tap("不关联账户")
        tap("editor.save")
        XCTAssertTrue(app.buttons["book.notice"].waitForExistence(timeout: 5))
        let rows: [Record] = try await request("GET", base.appendingPathComponent("entries"), token: owner.token)
        XCTAssertEqual(rows.map(\.amount), [1230])
    }

    // 家人先消费 10 元，原本从 100 调至 110 的差额必须由用户重新核对为 20。
    func testRecalculateBeforeCommittingAdjustment() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let workspace = base.appendingPathComponent("workspace")
        let id = UUID().uuidString
        let account: [String: Any] = ["id": id, "name": "钱包", "kind": "cash", "opening": 10000]
        let original: Workspace = try await request("POST", workspace.appendingPathComponent("accounts"), token: owner.token, body: account)
        join(owner)
        tap("book.assets")
        tap("assets.account." + id)
        tap("account.adjust")
        fill("movement.amount", "110")
        let body: [String: Any] = ["id": UUID().uuidString, "amount": 1000, "kind": "expense", "date": "2026-05-01",
                                   "bookId": try XCTUnwrap(original.books.first).id, "accountId": id, "category": "交通"]
        let _: Workspace = try await request("POST", workspace.appendingPathComponent("entries"), token: owner.token, body: body)
        tap("movement.save")
        XCTAssertTrue(app.buttons["movement.recalculate"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["movement.save"].isEnabled)
        capture("调账前余额已改变")
        tap("movement.recalculate")
        let pending: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertTrue(pending.movements.isEmpty)
        XCTAssertEqual(app.textFields["movement.amount"].value as? String, "110")
        tap("movement.save")
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '110.00'"),
                                              object: app.staticTexts["account.balance"])
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 6), .completed)
        let saved: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertEqual(saved.movements.map(\.amount), [2000])
    }

    // 设备 A 看到欠款 80，设备 B 抢先还了 30。A 只能核对并另行确认余下的 50。
    func testPartialPaymentOnOtherDeviceInvalidatesFilledDebt() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let workspace = base.appendingPathComponent("workspace")
        let wallet = UUID().uuidString
        let card = UUID().uuidString
        let accounts = workspace.appendingPathComponent("accounts")
        let _: Workspace = try await request("POST", accounts, token: owner.token,
                                             body: ["id": wallet, "kind": "cash", "opening": 10000, "name": "现金"])
        let _: Workspace = try await request("POST", accounts, token: owner.token,
                                             body: ["id": card, "kind": "credit", "opening": -8000, "name": "信用卡"])
        join(owner)
        tap("book.assets")
        tap("assets.transfer")
        tap("movement.fillDebt")
        XCTAssertEqual(app.textFields["movement.amount"].value as? String, "80.00")
        let other: [String: Any] = ["id": UUID().uuidString, "accountId": wallet, "toAccountId": card,
                                    "kind": "transfer", "amount": 3000, "date": "2026-05-01", "expectedBalance": -8000]
        let _: Workspace = try await request("POST", workspace.appendingPathComponent("movements"),
                                             token: owner.token, body: other)
        tap("movement.save")
        XCTAssertTrue(app.buttons["movement.refillDebt"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["movement.save"].isEnabled)
        let before: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertEqual(before.movements.map(\.amount), [3000])
        tap("movement.refillDebt")
        XCTAssertEqual(app.textFields["movement.amount"].value as? String, "50.00")
        tap("movement.save")
        XCTAssertTrue(app.buttons["assets.transfer"].waitForExistence(timeout: 8))
        let after: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertEqual(after.movements.map(\.amount).sorted(), [3000, 5000])
    }

    func testCompareLatestThenRemoveOnAnotherDevice() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let entries = base.appendingPathComponent("entries")
        let id = UUID().uuidString.lowercased()
        let target = entries.appendingPathComponent(id)
        let today = Date().formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        var body: [String: Any] = ["id": id, "amount": 1230, "kind": "expense", "category": "餐饮",
                                   "date": today, "note": "午餐"]
        let original: Record = try await request("POST", entries, token: owner.token, body: body)
        XCTAssertEqual(original.revision, 1)
        XCTAssertEqual(original.id, id)

        join(owner)
        XCTAssertTrue(app.buttons["entry." + id].waitForExistence(timeout: 40))
        tap("entry." + id)
        tap("category.交通")
        XCTAssertTrue(app.buttons["category.交通"].isSelected)

        // 新版只改分类，同时创建者只改备注。冲突后应展示两项差异，使用新版不再写入。
        body["note"] = "家庭聚餐"
        let latest: Record = try await request("PUT", target, token: owner.token, body: body, revision: 1)
        XCTAssertEqual(latest, Record(id: id, kind: "expense", category: "餐饮", date: today,
                                      note: "家庭聚餐", author: "家人", amount: 1230, revision: 2))
        tap("editor.save")
        XCTAssertTrue(app.buttons["editor.acceptLatest"].waitForExistence(timeout: 10))
        for field in ["分类", "备注", "交通", "餐饮", "午餐", "家庭聚餐"] {
            let match = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", field, field)
            XCTAssertTrue(app.descendants(matching: .any).matching(match).firstMatch.exists, "差异缺失 \(field)")
        }
        capture("核对家人修改")
        tap("editor.acceptLatest")
        XCTAssertTrue(app.buttons["category.餐饮"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["category.餐饮"].isSelected)
        XCTAssertFalse(app.buttons["editor.more"].exists)
        let rows: [Record] = try await request("GET", entries, token: owner.token)
        XCTAssertEqual(rows, [latest])

        // 编辑页保持打开，另一端删除后由回前台触发同步。失效操作必须消失。
        let deleted: [String: String] = try await request("DELETE", target, token: owner.token, revision: 2)
        XCTAssertTrue(deleted.isEmpty)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["editor.removed.back"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["editor.save"].exists)
        XCTAssertFalse(app.buttons["editor.delete"].exists)
        XCTAssertFalse(app.textFields["editor.amount"].exists)
        capture("家人移除流水")
        tap("editor.removed.back")
        XCTAssertTrue(app.buttons["book.firstEntry"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["entry." + id].exists)
        let remaining: [Record] = try await request("GET", entries, token: owner.token)
        XCTAssertTrue(remaining.isEmpty)
    }
}
