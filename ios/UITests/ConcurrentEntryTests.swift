import XCTest

@MainActor
final class ConcurrentEntryTests: XCTestCase {
    private struct Access: Decodable {
        let token: String
        let code: String
    }

    private struct Record: Decodable, Equatable {
        let id, kind, category, date, note, author: String
        struct Split: Decodable, Equatable {
            let category: String
            let amount: Int
        }

        var splits: [Split]?
        let amount, revision: Int
    }

    private let app = XCUIApplication()

    // 创建者走旧版接口，另一位成员用 App 修改同一流水。仅允许连接测试脚本的本机临时服务。
    private func launchLocal(session: UUID = UUID()) throws -> URL {
        continueAfterFailure = false
        app.launchEnvironment["LEDGER_TEST_SESSION"] = session.uuidString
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
        app.buttons[id].tapLedgerButton(id, file: file, line: line)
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

    // 由另一位成员写入上一年的流水，核对双向合并和仅收入日，不依赖今天是几月。
    func testAnnualDiary() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let year = Calendar(identifier: .gregorian).component(.year, from: Date()) - 1
        let entries = base.appendingPathComponent("entries")
        for (date, expense, cents) in [("01-01", true, 30000), ("06-30", true, 10000),
                                       ("07-01", true, 5000), ("12-30", false, 30000),
                                       ("12-31", true, 1200), ("12-31", false, 800)] {
            let body: [String: Any] = ["id": UUID().uuidString, "date": "\(year)-" + date, "amount": cents,
                                       "category": expense ? "餐饮" : "工资", "kind": expense ? "expense" : "income"]
            let _: Record = try await request("POST", entries, token: owner.token, body: body)
        }
        let other = UUID().uuidString
        let _: Workspace = try await request("POST", base.appendingPathComponent("workspace/books"), token: owner.token,
                                             body: ["id": other, "name": "旅行", "icon": "airplane"])
        join(owner)
        tap("book.stats")
        tap("analysis.year")
        let days = app.staticTexts["diary.days"]
        XCTAssertTrue(days.waitForExistence(timeout: 6))
        XCTAssertEqual(days.label, "已记账 0 天")
        tap("analysis.previous")
        XCTAssertEqual(days.label, "已记账 5 天")
        tap("analysis.income")
        XCTAssertEqual(days.label, "已记账 5 天")
        tap("analysis.expense")

        // 从趋势图外侧滚动，避开图表拖选和悬浮底栏，防止小屏将模式开关滑到标题下。
        let mode = app.buttons["支出总额"]
        for _ in 0..<3 where mode.frame.midY > 235 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.73))
            let end = start.withOffset(CGVector(dx: 0, dy: -min(300, mode.frame.midY - 180)))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(mode.isHittable)
        let readout = app.descendants(matching: .any)["diary.readout"]
        XCTAssertTrue(readout.waitForExistence(timeout: 6))
        XCTAssertTrue(readout.label.contains("2 笔 · 支出 ¥12.00"))
        capture("记账日记笔数")
        tap("支出总额")
        XCTAssertTrue(app.buttons["支出总额"].isSelected)
        XCTAssertEqual(days.label, "已记账 5 天")
        XCTAssertTrue(app.staticTexts["仅收入"].exists)
        tap("diary.previous")
        XCTAssertTrue(readout.label.contains("1 笔 · 支出 ¥0.00"))
        capture("记账日记支出")
        tap("diary.next")
        XCTAssertFalse(app.buttons["diary.next"].isEnabled)

        // 上半年网格中部没有流水，点击后读数应随选点变化。
        mode.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1))
            .withOffset(CGVector(dx: 0, dy: 68)).tap()
        XCTAssertTrue(readout.label.contains("未记账"))

        tap("book.manage")
        tap("books.choose." + other)
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '已记账 0 天'"), object: days)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 6), .completed)
        XCTAssertFalse(readout.exists)
    }

    func testSharedTodoVariablePayment() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let url = base.appendingPathComponent("workspace")
        let before: Workspace = try await request("GET", url, token: owner.token)
        let book = try XCTUnwrap(before.books.first)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let spec: [String: Any] = ["title": "本月电费", "start": format.string(from: Date()), "unit": "month", "step": 1,
                                   "expense": ["bookId": book.id, "category": "居家"]]
        let _: Workspace = try await request("POST", url.appendingPathComponent("todos"), token: owner.token,
                                             body: ["action": "create", "id": UUID().uuidString, "spec": spec])
        join(owner)
        tap("book.family")
        let privacy = app.switches["family.hideAmounts"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 6))
        let control = privacy.switches.firstMatch
        if !privacy.isHittable { app.swipeUp() }
        let target = control.exists ? control : privacy
        target.coordinate(withNormalizedOffset: CGVector(dx: control.exists ? 0.5 : 0.92, dy: 0.5)).tap()
        XCTAssertEqual(privacy.value as? String, "1")
        tap("family.done")
        tap("book.todos")
        tap("todo.quick")
        XCTAssertFalse(app.buttons["todo.complete"].isEnabled)
        fill("todo.amount", "128.50")
        capture("家庭电费实付")
        tap("todo.complete")
        XCTAssertTrue(app.buttons["todo.bill"].waitForExistence(timeout: 8))
        let saved: Workspace = try await request("GET", url, token: owner.token)
        XCTAssertEqual(saved.entries.map(\.amount), [12850])
        XCTAssertEqual(saved.entries.first?.category, "居家")
        XCTAssertEqual(saved.entries.first?.author, "Kai")
        XCTAssertEqual(saved.entries.first?.note, "本月电费")
        XCTAssertEqual(app.buttons["todo.bill"].label, "查看账单")
        tap("todo.month")
        XCTAssertTrue(app.buttons["todo.month.close"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["关联支出"].exists)
        let amount = NSPredicate(format: "label CONTAINS '128.50'")
        XCTAssertFalse(app.staticTexts.matching(amount).firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(amount).firstMatch.exists)
        capture("月度待办隐藏金额")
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

    // 跳过录入手势，直接检查最后一行连续展开、收起后的真实位置。
    func testRepeatedSplitDetailAboveToolbar() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let url = base.appendingPathComponent("workspace")
        let before: Workspace = try await request("GET", url, token: owner.token)
        let book = try XCTUnwrap(before.books.first)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let id = UUID().uuidString.lowercased()
        let parts: [[String: Any]] = [["category": "餐饮", "amount": 6214], ["category": "交通", "amount": 12426]]
        let body: [String: Any] = ["id": id, "amount": 18640, "kind": "expense", "category": "餐饮",
                                   "bookId": book.id, "date": format.string(from: Date()), "splits": parts]
        let _: Workspace = try await request("POST", url.appendingPathComponent("splits"), token: owner.token, body: body)
        join(owner)
        for _ in 0..<3 {
            tap("entry.splits." + id)
            let share = app.buttons["liquid.交通"]
            XCTAssertTrue(share.waitForExistence(timeout: 4))
            XCTAssertTrue(share.isHittable)
            XCTAssertLessThan(share.frame.maxY, app.buttons["book.add"].frame.minY)
            tap("entry.splits." + id)
            XCTAssertTrue(share.waitForNonExistence(timeout: 4))
        }
    }

    // 拖放、手动分配、回读金额和报表下钻覆盖同一笔流水。
    func testSplitExpense() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let url = base.appendingPathComponent("workspace")
        join(owner)
        tap("book.add")
        fill("editor.amount", "186.40")
        tap("editor.split")
        let food = app.buttons["split.add.餐饮"]
        XCTAssertTrue(food.waitForExistence(timeout: 6))
        let pool = app.buttons["split.remaining"]
        XCTAssertTrue(food.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(pool.wait(for: \.isHittable, toEqual: true, timeout: 6))
        // 从分类图标拖到待分配圆心，留出系统识别拖放目标的时间。
        let source = food.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        let target = pool.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        source.press(forDuration: 1, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.textFields["split.amount.餐饮"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["split.done"].isEnabled)
        tap("split.add.交通")
        tap("split.add.购物")
        tap("liquid.餐饮")
        app.textFields["split.amount.餐饮"].typeText("50.11")
        tap("split.keyboard")
        XCTAssertTrue(app.staticTexts["split.status"].label.contains("136.29"))
        tap("split.divide")
        XCTAssertEqual(app.textFields["split.amount.餐饮"].value as? String, "62.14")
        capture("三类均分")
        tap("split.remove.购物")
        XCTAssertFalse(app.buttons["split.done"].isEnabled)
        tap("split.fill.交通")
        capture("拆分填余款")
        tap("split.done")
        let pending: Workspace = try await request("GET", url, token: owner.token)
        XCTAssertTrue(pending.entries.isEmpty)
        tap("editor.save")
        XCTAssertTrue(app.buttons["book.add"].waitForExistence(timeout: 8))
        let saved: Workspace = try await request("GET", url, token: owner.token)
        XCTAssertEqual(saved.entries.count, 1)
        let record = try XCTUnwrap(saved.entries.first)
        XCTAssertEqual(record.amount, 18640)
        XCTAssertEqual(record.splits?.map(\.amount), [6214, 12426])
        XCTAssertEqual(record.splits?.map(\.category), ["餐饮", "交通"])
        tap("entry.splits." + record.id)
        let share = app.buttons["liquid.交通"]
        XCTAssertTrue(share.waitForExistence(timeout: 4))
        XCTAssertTrue(share.isHittable)
        capture("整笔流水")
        XCTAssertLessThan(share.frame.maxY, app.buttons["book.add"].frame.minY)
        tap("book.stats")
        app.swipeUp()
        tap("analysis.category.交通")
        XCTAssertTrue(app.staticTexts["report.total"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["report.total"].label.contains("124.26"))
        tap("report.splits." + record.id)
        let reportShare = app.buttons["liquid.交通"]
        XCTAssertTrue(reportShare.waitForExistence(timeout: 4))
        XCTAssertTrue(reportShare.isHittable)
        XCTAssertTrue(reportShare.label.contains("124.26"))
        capture("报表展开整笔构成")
        tap("report.splits." + record.id)
        tap("entry." + record.id)
        XCTAssertTrue(app.buttons["editor.split"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.textFields["editor.amount"].value as? String, "186.40")
        tap("editor.split")
        tap("split.divide")
        tap("split.cancel")
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
    }

    func testTransferPickerAndDebtPreview() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let workspace = base.appendingPathComponent("workspace")
        let examples = [("招商储蓄卡", "bank", 500000), ("招商信用卡", "credit", -120000),
                        ("微信钱包", "wechat", 180000), ("旅行备用金", "cash", 9000),
                        ("支付宝", "alipay", 30000), ("ABC", "loan", -20000)]
        var ids: [String] = []
        for (name, kind, opening) in examples {
            let id = UUID().uuidString.lowercased()
            ids.append(id)
            let _: Workspace = try await request("POST", workspace.appendingPathComponent("accounts"), token: owner.token,
                                                 body: ["id": id, "kind": kind, "opening": opening, "name": name])
        }
        join(owner)
        tap("book.assets")
        tap("assets.hide")
        tap("assets.transfer")
        XCTAssertFalse(app.buttons["movement.fillDebt"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["movement.liquid"].exists)
        XCTAssertFalse(app.buttons["movement.to"].label.contains("1,200"))
        tap("movement.from")
        let wallet = app.buttons["movement.choose." + ids[2]]
        XCTAssertTrue(wallet.waitForExistence(timeout: 5))
        XCTAssertFalse(wallet.label.contains("1,800"))
        tap("movement.closePicker")
        tap("movement.cancel")
        tap("assets.hide")
        tap("assets.transfer")
        tap("movement.fillDebt")
        XCTAssertTrue(app.buttons["movement.to"].label.contains("预计还清"))
        let liquid = app.descendants(matching: .any)["movement.liquid"]
        XCTAssertTrue(liquid.label.contains("预计还清"))
        capture("填入全部欠款")
        tap("movement.to")
        fill("movement.search", "ABC")
        XCTAssertFalse(wallet.exists)
        tap("movement.choose." + ids[5])
        XCTAssertTrue(app.buttons["movement.to"].label.contains("ABC"))
        XCTAssertFalse(app.buttons["movement.save"].isEnabled)
        fill("movement.amount", "80")
        tap("movement.from")
        capture("选择转出账户")
        tap("movement.choose." + ids[2])
        XCTAssertTrue(app.buttons["movement.closePicker"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["movement.from"].label.contains("微信钱包"))
        XCTAssertTrue(app.buttons["movement.from"].label.contains("1,720.00"))
        XCTAssertTrue(app.buttons["movement.to"].label.contains("120.00"))
        tap("movement.from")
        tap("movement.choose." + ids[5])
        XCTAssertTrue(app.buttons["movement.closePicker"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["movement.from"].label.contains("ABC"))
        XCTAssertTrue(app.buttons["movement.to"].label.contains("微信钱包"))
        XCTAssertEqual(app.textFields["movement.amount"].value as? String, "80")
        tap("movement.swap")
        XCTAssertTrue(liquid.label.contains("120.00"))
        capture("还款后余额")
        let draft: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertTrue(draft.movements.isEmpty)
        tap("movement.save")
        XCTAssertTrue(app.buttons["assets.transfer"].waitForExistence(timeout: 8))
        let saved: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertEqual(saved.movements.map(\.amount), [8000])
        tap("assets.transfer")
        fill("movement.amount", "1500")
        XCTAssertTrue(liquid.label.contains("预计正余额"))
        XCTAssertTrue(liquid.label.contains("300.00"))
        capture("超额还款")
        tap("movement.save")
        XCTAssertTrue(app.alerts["核对还款金额"].waitForExistence(timeout: 4))
        app.alerts.buttons["取消"].tap()
        let afterCancel: Workspace = try await request("GET", workspace, token: owner.token)
        XCTAssertEqual(afterCancel.movements.map(\.amount), [8000])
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

// 仅在显式指定的独立模拟器中验证系统通知，避免修改日常测试设备的通知授权。
extension ConcurrentEntryTests {
    func testLiveTodoReminder() async throws {
        let mode = ProcessInfo.processInfo.environment["LEDGER_LIVE_REMINDER_TEST"]
        try XCTSkipUnless(mode == "background" || mode == "cold", "系统通知测试需要独立模拟器和显式启动参数")
        // 冷启动由系统拉起，必须与首次启动使用相同的隔离钥匙串。
        let session = ProcessInfo.processInfo.environment["LEDGER_TEST_SESSION"].flatMap(UUID.init(uuidString:))
        try XCTSkipIf(mode == "cold" && session == nil, "请先向临时模拟器注入独立测试会话")
        let base = try launchLocal(session: session ?? UUID())
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        // 触发时间只精确到分钟。给后台场景留足时间跨过 60 秒权限窗口，冷启动独立验证。
        let delay: TimeInterval = mode == "background" ? 165 : 120
        let fire = Date().addingTimeInterval(delay)
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        let minute = Calendar.current.component(.hour, from: fire) * 60 + Calendar.current.component(.minute, from: fire)
        let spec: [String: Any] = ["title": "宝宝保健", "start": format.string(from: fire), "unit": "once",
                                   "step": 1, "minute": minute, "advance": 0]
        let _: Workspace = try await request("POST", base.appendingPathComponent("workspace/todos"), token: owner.token,
                                             body: ["action": "create", "id": UUID().uuidString, "spec": spec])
        join(owner)
        tap("book.todos")
        let spring = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if app.buttons["开启通知"].waitForExistence(timeout: 4) {
            tap("开启通知")
            let allow = spring.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
            XCTAssertTrue(allow.waitForExistence(timeout: 6))
            allow.tap()
        }
        capture("小屏通知")
        tap("todo.close")
        capture("小屏首页")
        XCUIDevice.shared.press(.home)
        if mode == "cold" { app.terminate() }
        let banner = spring.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '宝宝保健'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: delay + 8))
        banner.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["todo.complete"].waitForExistence(timeout: 15))
        capture("通知进入详情")
        tap("todo.complete")
        XCTAssertTrue(app.buttons["book.todos"].waitForExistence(timeout: 6))
        let saved: Workspace = try await request("GET", base.appendingPathComponent("workspace"), token: owner.token)
        XCTAssertTrue(saved.entries.isEmpty)
    }
}

extension ConcurrentEntryTests {
    func testTodoCompletionUndoAndMonth() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let url = base.appendingPathComponent("workspace")
        let before: Workspace = try await request("GET", url, token: owner.token)
        let book = try XCTUnwrap(before.books.first)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        for (i, title) in ["儿童保健", "缴纳停车费", "领取体检报告"].enumerated() {
            var spec: [String: Any] = ["title": title, "unit": "once", "step": 1,
                                       "start": format.string(from: Date())]
            if i == 1 { spec["expense"] = ["bookId": book.id, "category": "交通", "amount": 90000] }
            let _: Workspace = try await request("POST", url.appendingPathComponent("todos"), token: owner.token,
                                                 body: ["action": "create", "id": UUID().uuidString, "spec": spec])
        }
        join(owner)
        tap("book.todos")
        let buttons = app.buttons.matching(identifier: "todo.quick")
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 6))
        capture("今日清单")
        let fixed = buttons.matching(NSPredicate(format: "label CONTAINS '900.00'")).firstMatch
        XCTAssertTrue(fixed.exists)
        fixed.tap()
        XCTAssertTrue(app.buttons["todo.bill"].waitForExistence(timeout: 6))
        tap("todo.undo")
        tap("仅撤销完成，保留账目")
        let reuse = buttons.matching(NSPredicate(format: "label CONTAINS '保留原账目'")).firstMatch
        XCTAssertTrue(reuse.waitForExistence(timeout: 6))
        reuse.tap()
        XCTAssertTrue(app.buttons["todo.bill"].waitForExistence(timeout: 6))
        let saved: Workspace = try await request("GET", url, token: owner.token)
        XCTAssertEqual(saved.entries.map(\.amount), [90000])
        // 已完成的行会离场，按事项身份定位，避免第二次点击仍落在同一行。
        for title in ["儿童保健", "领取体检报告"] {
            let action = buttons.matching(NSPredicate(format: "label == %@", "完成" + title)).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 6), title)
            XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 6), title)
            XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 6), title)
            action.tap()
            XCTAssertTrue(action.waitForNonExistence(timeout: 6), title)
        }
        XCTAssertTrue(app.buttons["todo.history"].waitForExistence(timeout: 6))
        capture("全部处理完毕")
        tap("todo.month")
        XCTAssertTrue(app.navigationBars["月度待办"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["关联支出"].exists)
        capture("当月汇总")
        tap("todo.month.close")
        tap("todo.history")
        let undo = app.buttons.matching(identifier: "todo.undo").firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        undo.tap()
        tap("恢复为待处理")
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 6))
        tap("todo.open")
        tap("todo.skip")
        XCTAssertTrue(app.buttons["todo.history"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["完成 2 项 · 跳过 1 项"].exists)
    }
}

extension ConcurrentEntryTests {
    func testBudgetAllocationAndComposition() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "家人"])
        let url = base.appendingPathComponent("workspace")
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let day = format.string(from: Date())
        let id = UUID().uuidString.lowercased()
        for (kind, path, value) in [("expense", "餐饮", 8000), ("income", "工资", 50000)] {
            let _: Record = try await request("POST", base.appendingPathComponent("entries"), token: owner.token,
                body: ["id": kind == "expense" ? id : UUID().uuidString, "date": day, "amount": value,
                       "kind": kind, "category": path])
        }
        join(owner)
        tap("book.composition")
        XCTAssertTrue(app.staticTexts["month.difference"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["month.difference"].label.contains("420.00"))
        capture("月度收支构成")
        tap("liquid.month.negative")
        XCTAssertTrue(app.staticTexts["report.total"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["report.total"].label.contains("80.00"))
        tap("report.detail." + id)
        XCTAssertTrue(app.staticTexts["记账日"].waitForExistence(timeout: 4))
        capture("展开流水")
        tap("report.detail." + id)
        tap("report.done")
        tap("book.composition")
        tap("book.budget")
        tap("budget.total")
        fill("budget.amount", "100")
        tap("budget.save")
        tap("budget.allocate")
        tap("split.add.餐饮")
        tap("split.add.交通")
        fill("split.amount.餐饮", "60")
        tap("split.keyboard")
        tap("split.fill.交通")
        capture("预算分配")
        tap("split.done")
        XCTAssertTrue(app.buttons["budget.allocate"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["budget.remaining"].label.contains("20.00"))
        struct Limits: Decodable {
            struct Row: Decodable { let category: String; let amount: Int }
            let budgets: [Row]
        }
        let saved: Limits = try await request("GET", url, token: owner.token)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: saved.budgets.map { ($0.category, $0.amount) }),
                       ["": 10000, "餐饮": 6000, "交通": 4000])
        capture("预算消耗")
    }

    func testAccountAndMemberBreakdown() async throws {
        let base = try launchLocal()
        let owner: Access = try await request("POST", base.appendingPathComponent("create"), body: ["name": "小安"])
        let url = base.appendingPathComponent("workspace")
        let bank = UUID().uuidString.lowercased()
        for (id, kind, name, cents) in [(bank, "bank", "工资卡", 100000), (UUID().uuidString, "credit", "信用卡", -30000)] {
            let _: Workspace = try await request("POST", url.appendingPathComponent("accounts"), token: owner.token,
                                                 body: ["id": id, "kind": kind, "opening": cents, "name": name])
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let _: Record = try await request("POST", base.appendingPathComponent("entries"), token: owner.token,
            body: ["id": UUID().uuidString, "date": format.string(from: Date()), "amount": 15000,
                   "category": "餐饮", "kind": "expense"])
        join(owner)
        tap("book.add")
        XCTAssertFalse(app.buttons["editor.split"].isEnabled)
        fill("editor.amount", "50")
        XCTAssertTrue(app.buttons["editor.split"].isEnabled)
        tap("category.交通")
        capture("金额右侧拆分入口")
        tap("editor.save")
        XCTAssertTrue(app.buttons["book.add"].waitForExistence(timeout: 6))
        tap("book.stats")
        app.swipeUp()
        tap("analysis.members")
        let author = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'analysis.member.' AND label CONTAINS 'Kai'")).firstMatch
        XCTAssertTrue(author.waitForExistence(timeout: 4))
        XCTAssertTrue(author.isHittable)
        capture("成员支出")
        author.tap()
        XCTAssertTrue(app.staticTexts["report.total"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["report.total"].label.contains("50.00"))
        tap("report.done")
        tap("book.assets")
        tap("assets.composition")
        XCTAssertTrue(app.staticTexts["assets.difference"].label.contains("700.00"))
        tap("liquid.assets.positive")
        capture("净资产与账户")
        tap("liquid." + bank)
        XCTAssertTrue(app.staticTexts["account.balance"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["account.balance"].label.contains("1,000.00"))
    }
}
