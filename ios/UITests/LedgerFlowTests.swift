import XCTest

@MainActor
final class LedgerFlowTests: XCTestCase {
    private let app = XCUIApplication()

    private func tap(_ button: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = app.buttons[button]
        XCTAssertTrue(target.waitForExistence(timeout: 8), "按钮缺失 \(button)", file: file, line: line)
        target.tap()
    }

    private func amount(_ key: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = app.staticTexts[key.contains(".") ? key : "book." + key]
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", expected)
        let shown = XCTNSPredicateExpectation(predicate: predicate, object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed, file: file, line: line)
        XCTAssertEqual(text.label.filter { $0.isNumber || $0 == "." || $0 == "-" || $0 == "−" }, expected,
                       file: file, line: line)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func addEntry(_ value: String, income: Bool) {
        tap("book.add")
        let field = app.textFields["editor.amount"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        if income { tap("editor.income") }
        field.tap()
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        field.typeText(value)
        if !income { capture("快速记账") }
        tap("editor.save")
    }

    private func launchLocal() throws -> URL {
        continueAfterFailure = false
        // 每次用全新的测试钥匙串，只有验证为本机临时服务后才提交测试数据。
        app.launchEnvironment["LEDGER_TEST_SESSION"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let server = app.textFields["welcome.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        let address = try XCTUnwrap(server.value as? String)
        try XCTSkipUnless(address.hasPrefix("http://127.0.0.1:"), "使用 ios/test.sh 启动隔离服务")
        return try XCTUnwrap(URL(string: address))
    }

    // 登录后要先完成认证和首份家庭快照两次请求，首次渲染也可能等待模拟器冷启动。
    // 先检查首页就绪或明确报错，再按原有的金额断言校验实际数据。
    private func waitForLedger(file: StaticString = #filePath, line: UInt = #line) {
        let ready = app.buttons["book.add"]
        let alert = app.alerts.firstMatch
        let initialSync = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            ready.exists || alert.exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [initialSync], timeout: 40), .completed,
                       "认证后未进入家庭账本", file: file, line: line)
        XCTAssertFalse(alert.exists, "同步时出现错误提示", file: file, line: line)
        XCTAssertTrue(ready.isEnabled, "首页尚未就绪", file: file, line: line)
    }

    func testHouseholdLedger() throws {
        _ = try launchLocal()
        let server = app.textFields["welcome.server"]
        capture("首次使用")
        tap("welcome.privacy")
        XCTAssertTrue(app.navigationBars["隐私与数据"].waitForExistence(timeout: 8))
        capture("隐私与数据")
        tap("完成")
        let name = app.textFields["welcome.name"]
        name.tap()
        name.typeText("Lin")
        tap("welcome.submit")
        waitForLedger()
        amount("spent", "0.00")
        addEntry("12.30", income: false)
        amount("spent", "12.30")
        addEntry("100", income: true)
        amount("income", "100.00")
        amount("balance", "87.70")
        capture("月度明细")
        tap("book.stats")
        XCTAssertTrue(app.descendants(matching: .any)["stats.expense.餐饮"].waitForExistence(timeout: 5))
        capture("分类统计")
        tap("book.details")
        tap("book.search")
        let query = app.textFields["book.query"]
        query.tap()
        query.typeText("absent")
        let emptySearch = app.staticTexts["没有匹配的明细"]
        XCTAssertTrue(emptySearch.waitForExistence(timeout: 5))
        XCTAssertTrue(emptySearch.isHittable, "空结果提示应在键盘上方可见")
        XCTAssertTrue(app.buttons["book.previousMonth"].isHittable)
        capture("明细搜索")
        tap("book.search")
        amount("spent", "12.30")
        tap("book.previousMonth")
        amount("spent", "0.00")
        tap("book.nextMonth")
        amount("spent", "12.30")

        // 重新启动后必须从钥匙串恢复登录并读取服务器的数据。
        app.terminate()
        app.launch()
        waitForLedger()
        amount("balance", "87.70")
        let expense = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry.' AND label CONTAINS '餐饮'")).firstMatch
        XCTAssertTrue(expense.waitForExistence(timeout: 5))
        expense.tap()
        tap("category.交通")
        tap("editor.save")
        let edited = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry.' AND label CONTAINS '交通'")).firstMatch
        XCTAssertTrue(edited.waitForExistence(timeout: 5))
        edited.tap()
        tap("editor.delete")
        tap("确认删除")
        amount("spent", "0.00")
        amount("balance", "100.00")
        tap("book.family")
        XCTAssertTrue(app.buttons["family.invite"].waitForExistence(timeout: 6))
        capture("家庭管理")
        tap("family.rotateInvite")
        tap("确认更新")
        revealAccountActions()
        tap("family.delete")
        tap("确认注销")
        XCTAssertTrue(server.waitForExistence(timeout: 6))
    }

    // 小屏上的账户操作在家庭列表末尾，更新结束后滚动到真实可点的位置。
    private func revealAccountActions() {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"),
                                              object: app.buttons["family.done"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        let target = app.buttons["family.delete"]
        if !target.exists || !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.waitForExistence(timeout: 6))
        XCTAssertTrue(target.isHittable)
        capture("家庭账户操作")
    }

    // 一名家长通过 API 创建家庭，另一台设备加入、记账，再切换为创建者恢复测试。
    func testJoinAndRecover() async throws {
        struct Access: Decodable {
            let code: String
            let recoveryCode: String
        }

        let base = try launchLocal()
        var request = URLRequest(url: base.appendingPathComponent("api/create"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["name": "家长"])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let access = try JSONDecoder().decode(Access.self, from: data)

        tap("加入家庭")
        let name = app.textFields["welcome.name"]
        name.tap()
        name.typeText("Kai")
        let code = app.secureTextFields["welcome.invite"]
        code.tap()
        code.typeText(access.code.lowercased())
        tap("welcome.submit")
        waitForLedger()
        amount("spent", "0.00")
        addEntry("7.01", income: false)
        amount("spent", "7.01")
        tap("book.family")
        XCTAssertTrue(app.staticTexts["家长"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["family.invite"].exists)
        tap("family.leave")
        tap("确认退出")
        tap("换机恢复")
        let recovery = app.secureTextFields["welcome.recovery"]
        recovery.tap()
        recovery.typeText(access.recoveryCode.lowercased())
        tap("welcome.submit")
        waitForLedger()
        amount("spent", "7.01")
        tap("book.family")
        tap("移除")
        tap("确认移除")
        revealAccountActions()
        let delete = app.buttons["family.delete"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: delete)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
        tap("family.delete")
        tap("确认注销")
        XCTAssertTrue(app.textFields["welcome.name"].waitForExistence(timeout: 6))
    }

    private func fill(_ identifier: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[identifier]
        XCTAssertTrue(field.waitForExistence(timeout: 8), identifier, file: file, line: line)
        field.tap()
        field.typeText(value)
    }

    private func createHome() throws {
        _ = try launchLocal()
        fill("welcome.name", "Lin")
        tap("welcome.submit")
        waitForLedger()
        amount("spent", "0.00")
    }

    private func row(_ prefix: String, named text: String) -> XCUIElement {
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", prefix, text)
        return app.buttons.matching(predicate).firstMatch
    }

    func testBookBudgetAndCharts() throws {
        try createHome()
        tap("book.manage")
        tap("books.add")
        tap("books.icon.旅行")
        capture("新建账本")
        tap("books.save")
        let trip = row("books.choose.", named: "旅行账本")
        XCTAssertTrue(trip.waitForExistence(timeout: 6))
        capture("账本管理")
        trip.tap()
        addEntry("27.50", income: false)
        amount("spent", "27.50")
        tap("book.budget")
        tap("budget.total")
        fill("budget.amount", "100")
        tap("budget.save")
        amount("budget.remaining", "72.50")
        tap("budget.add")
        tap("budget.choice.餐饮")
        fill("budget.amount", "20")
        capture("分类预算编辑")
        tap("budget.save")
        XCTAssertTrue(app.buttons["budget.category.餐饮"].waitForExistence(timeout: 6))
        capture("预算管家")
        tap("budget.next")
        tap("budget.copy")
        amount("budget.remaining", "100.00")
        tap("budget.previous")
        amount("budget.remaining", "72.50")
        tap("budget.year")
        amount("budget.spent", "27.50")
        tap("budget.total")
        fill("budget.amount", "200")
        tap("budget.save")
        amount("budget.remaining", "172.50")
        tap("budget.month")
        amount("budget.remaining", "72.50")
        tap("book.stats")
        amount("analysis.total", "27.50")
        tap("analysis.current")
        tap("analysis.day")
        amount("analysis.total", "27.50")
        tap("analysis.week")
        amount("analysis.total", "27.50")
        tap("analysis.bar")
        tap("analysis.year")
        amount("analysis.total", "27.50")
        XCTAssertTrue(app.staticTexts["analysis.highlight"].label.contains("27.50"))
        capture("年度柱状图")
        tap("analysis.income")
        amount("analysis.total", "0.00")
        tap("analysis.expense")
        amount("analysis.total", "27.50")
        app.swipeUp()
        XCTAssertTrue(app.buttons["analysis.category.餐饮"].waitForExistence(timeout: 6))
        capture("分类排行")
        tap("analysis.category.餐饮")
        tap("report.done")
        tap("book.details")
        tap("book.manage")
        let home = row("books.choose.", named: "家庭账本")
        XCTAssertTrue(home.waitForExistence(timeout: 6))
        home.tap()
        amount("spent", "0.00")
        tap("book.budget")
        amount("budget.spent", "0.00")
        XCTAssertFalse(app.staticTexts["budget.remaining"].exists)
        tap("book.manage")
        trip.tap()
        app.terminate()
        app.launch()
        waitForLedger()
        amount("spent", "27.50")
        tap("book.manage")
        row("books.edit.", named: "旅行账本").tap()
        XCTAssertFalse(app.buttons["books.delete"].isEnabled)
        tap("books.archive")
        tap("确认归档")
        tap("books.done")
        amount("spent", "0.00")
    }

    func testAccountTransferAdjustmentAndLinkedSpending() throws {
        try createHome()
        tap("book.assets")
        tap("assets.add")
        fill("account.name", "Wallet")
        fill("account.opening", "500")
        tap("account.save")
        amount("assets.net", "500.00")
        tap("assets.add")
        tap("account.kind.credit")
        fill("account.name", "Card")
        fill("account.opening", "80")
        capture("添加信用卡")
        tap("account.save")
        amount("assets.net", "420.00")
        amount("assets.debt", "80.00")
        tap("assets.transfer")
        fill("movement.amount", "20")
        capture("记录转账")
        tap("movement.save")
        amount("assets.total", "480.00")
        amount("assets.debt", "60.00")
        amount("assets.net", "420.00")
        capture("资产管家")
        tap("assets.analysis")
        amount("assets.slice.cash", "480.00")
        capture("资产分析")
        tap("负债构成")
        amount("assets.slice.credit", "60.00")
        tap("account.done")
        let wallet = row("assets.account.", named: "Wallet")
        XCTAssertTrue(wallet.waitForExistence(timeout: 6))
        wallet.tap()
        tap("account.adjust")
        fill("movement.amount", "490")
        capture("余额调整")
        tap("movement.save")
        amount("account.balance", "490.00")
        capture("账户变动记录")
        tap("account.done")
        tap("book.details")
        amount("spent", "0.00")
        amount("income", "0.00")
        tap("book.add")
        fill("editor.amount", "11.11")
        tap("收起键盘")
        tap("editor.account")
        tap("Wallet")
        tap("editor.save")
        amount("spent", "11.11")
        tap("book.assets")
        amount("assets.net", "418.89")
        wallet.tap()
        amount("account.balance", "478.89")
        XCTAssertFalse(app.buttons["account.delete"].isEnabled)
        tap("account.done")
        tap("assets.hide")
        XCTAssertFalse(app.staticTexts["assets.net"].label.contains("418"))
        tap("assets.hide")
        amount("assets.net", "418.89")

        // 删除关联支出后恢复原账户余额，不影响已完成的转账和调账。
        tap("book.details")
        row("entry.", named: "餐饮").tap()
        tap("editor.delete")
        tap("确认删除")
        amount("spent", "0.00")
        tap("book.assets")
        amount("assets.net", "430.00")
        wallet.tap()
        amount("account.balance", "490.00")
        let undo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'movement.undo.'")).firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        undo.tap()
        tap("确认撤销")
        amount("account.balance", "480.00")
        tap("account.done")
        amount("assets.net", "420.00")
    }
}
