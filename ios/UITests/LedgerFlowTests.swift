import XCTest

extension XCUIElement {
    // 已经可操作时直接点击，避免每次都等 XCTest 首次轮询。尚未就绪的按钮保留原等待和滚入视口行为。
    @MainActor
    func tapLedgerButton(_ name: String, file: StaticString, line: UInt) {
        guard exists || waitForExistence(timeout: 8) else {
            return XCTFail("按钮缺失 \(name)", file: file, line: line)
        }
        guard isEnabled || wait(for: \.isEnabled, toEqual: true, timeout: 8) else {
            return XCTFail("按钮尚不可用 \(name)", file: file, line: line)
        }
        tap()
    }
}

@MainActor
final class LedgerFlowTests: XCTestCase {
    private let app = XCUIApplication()

    private func tap(_ button: String, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons[button].tapLedgerButton(button, file: file, line: line)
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

    // 不读取服务地址。每次使用独立的钥匙串、偏好和目录，强退后重开同一份真库。
    private func startOnDevice() {
        continueAfterFailure = false
        app.launchEnvironment["LEDGER_TEST_SESSION"] = UUID().uuidString
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        capture("本机入口")
        tap("welcome.local")
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("本机账本"))
        amount("spent", "0.00")
    }

    func testLocalLedgerRelaunch() throws {
        startOnDevice()
        addEntry("100", income: true)
        addEntry("30", income: false)
        amount("balance", "70.00")
        app.terminate()
        app.launch()
        waitForLedger()
        amount("balance", "70.00")
        XCTAssertEqual(entryRows.count, 2)
        tap("book.stats")
        XCTAssertTrue(app.descendants(matching: .any)["stats.expense.餐饮"].waitForExistence(timeout: 5))
        tap("book.details")
        tap("book.family")
        XCTAssertTrue(app.navigationBars["本机设置"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["settings.excel"].exists)
        tap("space.cloud")
        tap("welcome.local")
        waitForLedger()
        amount("balance", "70.00")
    }

    func testLocalAccountsAndBudget() {
        startOnDevice()
        tap("book.assets")
        tap("assets.add")
        fill("account.name", "Cash")
        fill("account.opening", "200")
        tap("account.save")
        amount("assets.net", "200.00")
        tap("book.details")
        tap("book.manage")
        tap("books.add")
        tap("books.icon.旅行")
        tap("books.save")
        let trip = row("books.choose.", named: "旅行账本")
        XCTAssertTrue(trip.waitForExistence(timeout: 6))
        trip.tap()
        addEntry("27.50", income: false)
        amount("spent", "27.50")
        tap("book.budget")
        tap("budget.total")
        fill("budget.amount", "100")
        tap("budget.save")
        amount("budget.remaining", "72.50")
        app.terminate()
        app.launch()
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("旅行账本"))
        amount("spent", "27.50")
    }

    func testLocalLargeTextAndDarkSettings() {
        app.launchArguments = ["-ledger.appearance", "dark", "-UIPreferredContentSizeCategoryName",
                               "UICTContentSizeCategoryAccessibilityM"]
        startOnDevice()
        tap("book.family")
        XCTAssertTrue(app.buttons["space.cloud"].waitForExistence(timeout: 8))
        capture("深色大字本机设置")
        if !app.buttons["local.restore"].isHittable { app.swipeUp() }
        tap("local.restore")
        XCTAssertTrue(app.buttons["backup.select"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        capture("深色大字恢复入口")
    }

    func testLocalBackupDialogs() {
        startOnDevice()
        tap("book.family")
        XCTAssertTrue(app.buttons["local.export"].waitForExistence(timeout: 6))
        capture("本机设置")
        tap("local.export")
        let secret = UUID().uuidString.prefix(10).lowercased()
        for name in ["backup.password", "backup.repeat"] {
            let field = app.secureTextFields[name]
            XCTAssertTrue(field.waitForExistence(timeout: 6))
            field.tap()
            field.typeText(secret)
        }
        tap("backup.export")
        let panel = app.buttons.matching(NSPredicate(format: "label IN %@",
            ["取消", "Cancel", "关闭", "Close", "移动", "Move", "存储", "Save", "保存", "打开", "Open"])).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.94)))
        XCTAssertTrue(panel.waitForNonExistence(timeout: 6))
        app.navigationBars.buttons.firstMatch.tap()
        tap("local.restore")
        XCTAssertFalse(app.buttons["backup.restore"].isEnabled)
        tap("backup.select")
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        panel.tap()
        XCTAssertTrue(app.buttons["backup.select"].wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testPersonalLogin() throws {
        _ = try launchLocal()
        let username = "Lin" + UUID().uuidString.prefix(6)
        let password = String(UUID().uuidString.prefix(10))
        capture("个人登录")
        for first in [true, false] {
            if first { tap("welcome.register") }
            fill("welcome.username", username)
            let field = app.secureTextFields["welcome.password"]
            field.tap()
            field.typeText(password)
            XCTAssertTrue(app.buttons["welcome.submit"].isEnabled)
            tap("welcome.submit")
            waitForLedger()
            XCTAssertFalse(app.buttons["session.recovery"].exists)
            XCTAssertTrue(app.buttons["book.manage"].label.contains("个人账本"))
            // 新版 iOS 首次登录会询问是否保存密码，不把临时测试账号存入系统。
            let later = app.buttons.matching(NSPredicate(format: "label IN %@", ["以后", "Not Now"])).firstMatch
            if later.waitForExistence(timeout: 2) { later.tap() }
            if first {
                // 密码建议弹层消失后，系统才将触控交还给底栏。
                XCTAssertTrue(app.buttons["book.add"].wait(for: \.isHittable, toEqual: true, timeout: 6))
                addEntry("6.30", income: false)
            }
            amount("spent", "6.30")
            tap("book.family")
            XCTAssertTrue(app.navigationBars["个人设置"].waitForExistence(timeout: 6))
            XCTAssertFalse(app.buttons["family.invite"].exists)
            XCTAssertFalse(app.buttons["family.recovery"].exists)
            if !app.buttons["family.leave"].exists { app.swipeUp() }
            tap("family.leave")
            tap("确认退出")
        }
    }

    private func registerPersonal() throws -> URL {
        let server = try launchLocal()
        tap("welcome.register")
        fill("welcome.username", "Test" + UUID().uuidString.prefix(6))
        let password = app.secureTextFields["welcome.password"]
        password.tap()
        password.typeText(String(UUID().uuidString.prefix(12)))
        tap("welcome.submit")
        waitForLedger()
        let later = app.buttons.matching(NSPredicate(format: "label IN %@", ["以后", "Not Now"])).firstMatch
        if later.waitForExistence(timeout: 2) { later.tap() }
        // 密码提示消失前按钮已存在，但触控仍由系统弹层拦截。
        XCTAssertTrue(app.buttons["book.family"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        return server
    }

    func testSwitchBetweenPersonalAndLocal() throws {
        _ = try registerPersonal()
        tap("book.family")
        tap("space.local")
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("本机账本"))
        addEntry("16.20", income: false)
        amount("spent", "16.20")
        tap("book.family")
        tap("space.cloud")
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("个人账本"))
        amount("spent", "0.00")
        tap("book.family")
        if !app.buttons["family.leave"].exists { app.swipeUp() }
        tap("family.leave")
        tap("确认退出")
        tap("welcome.local")
        waitForLedger()
        amount("spent", "16.20")
    }

    func testLinkedInvitation() async throws {
        let server = try registerPersonal()
        var request = URLRequest(url: server.appendingPathComponent("api/create"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["name": "家庭创建人"])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let access = try JSONDecoder().decode(FamilyInvitation.self, from: data)
        tap("book.family")
        tap("space.join")
        fill("space.name", "Guest")
        let code = app.secureTextFields["space.code"]
        code.tap()
        code.typeText(access.code.lowercased())
        tap("space.confirm")
        XCTAssertTrue(app.navigationBars["加入家庭"].waitForNonExistence(timeout: 20))
        waitForLedger()
        // 空间切换会重建首页，等旧弹层完全退出后再点击新家庭的入口。
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.buttons["book.manage"].label.contains("家庭账本") && self.app.buttons["book.family"].isHittable
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        tap("book.family")
        XCTAssertTrue(app.staticTexts["家庭创建人"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["family.invite"].exists)
        tap("space.personal")
        XCTAssertTrue(app.navigationBars["我的家庭"].waitForNonExistence(timeout: 6))
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("个人账本"))
    }

    private struct FamilyInvitation: Decodable {
        let code: String
        let recoveryCode: String
    }

    func testExcelFileDialogs() throws {
        _ = try registerPersonal()
        tap("book.family")
        let link = app.buttons["settings.excel"]
        if !link.waitForExistence(timeout: 2) || !link.isHittable { app.swipeUp() }
        tap("settings.excel")
        capture("导入导出说明")
        // 仅验证系统文件面板能打开和取消，不向用户的文件位置写入测试数据。
        for action in ["excel.export", "excel.select"] {
            tap(action)
            let panel = app.buttons.matching(NSPredicate(format: "label IN %@",
                ["取消", "Cancel", "关闭", "Close", "移动", "Move", "存储", "Save", "保存", "打开", "Open"])).firstMatch
            XCTAssertTrue(panel.waitForExistence(timeout: 8))
            // 部分系统版本的导出面板只有移动按钮，从顶栏下滑即可取消。
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.94)))
            XCTAssertTrue(panel.waitForNonExistence(timeout: 6))
            XCTAssertTrue(app.buttons[action].isHittable)
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
    }

    private func createLinkedFamily() throws {
        _ = try registerPersonal()
        tap("book.family")
        tap("space.create")
        fill("space.name", "Lin")
        tap("space.confirm")
        // 保存后先销毁个人空间的表单。新家庭的恢复提示依赖权限验证及首份快照。
        XCTAssertTrue(app.navigationBars["创建家庭"].waitForNonExistence(timeout: 20))
        waitForLedger()
        XCTAssertTrue(app.buttons["session.recovery"].waitForExistence(timeout: 8))
    }

    func testPersonalSpacesAndSettings() throws {
        try createLinkedFamily()
        tap("book.family")
        tap("space.personal")
        XCTAssertTrue(app.navigationBars["我的家庭"].waitForNonExistence(timeout: 6))
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("个人账本"))
        tap("book.family")
        XCTAssertTrue(app.buttons["space.switch"].waitForExistence(timeout: 6))
        capture("个人空间")
        tap("settings.accounts")
        XCTAssertTrue(app.staticTexts["微信"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["支付宝"].exists)
        tap("catalog.add")
        fill("catalog.name", "Card")
        tap("catalog.save")
        XCTAssertTrue(app.staticTexts["Card"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("settings.categories")
        tap("catalog.manage.餐饮")
        tap("添加二级分类")
        fill("catalog.name", "Lunch")
        tap("catalog.save")
        XCTAssertTrue(app.staticTexts["Lunch"].waitForExistence(timeout: 6))
        capture("两级分类")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("settings.excel")
        XCTAssertTrue(app.buttons["excel.export"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["excel.select"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("family.done")
        tap("book.add")
        tap("category.餐饮 / Lunch")
        fill("editor.amount", "4.50")
        tap("editor.save")
        amount("spent", "4.50")
        tap("book.family")
        tap("space.switch")
        XCTAssertTrue(app.navigationBars["个人设置"].waitForNonExistence(timeout: 6))
        waitForLedger()
        amount("spent", "0.00")
    }

    // 先有一级旧账，再启用二级。核对父级、子级和未细分各自的明细范围。
    func testCategoryBreakdownAndIcons() throws {
        try createHome()
        tap("session.later")
        addEntry("2.00", income: false)
        amount("spent", "2.00")
        tap("book.family")
        tap("settings.categories")
        tap("catalog.manage.餐饮")
        tap("添加二级分类")
        tap("catalog.icon.cup.and.saucer.fill")
        XCTAssertTrue(app.buttons["catalog.photo"].exists)
        capture("分类图标")
        fill("catalog.name", "Lunch")
        tap("catalog.save")
        XCTAssertTrue(app.staticTexts["Lunch"].waitForExistence(timeout: 6))
        tap("收入")
        tap("catalog.manage.工资")
        XCTAssertFalse(app.buttons["添加二级分类"].exists)
        tap("更换图标")
        tap("catalog.icon.star.fill")
        tap("catalog.save")
        XCTAssertTrue(app.buttons["catalog.save"].waitForNonExistence(timeout: 6))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("family.done")
        tap("book.add")
        fill("editor.amount", "6.00")
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap("editor.reviewCategory")
        tap("category.餐饮 / Lunch")
        tap("editor.save")
        amount("spent", "8.00")
        tap("book.stats")
        amount("analysis.total", "8.00")
        app.swipeUp()
        tap("analysis.expand.餐饮")
        let lunch = app.buttons["liquid.餐饮 / Lunch"]
        XCTAssertTrue(lunch.waitForExistence(timeout: 4))
        XCTAssertTrue(lunch.isHittable)
        capture("支出细分")
        tap("analysis.expand.餐饮")
        XCTAssertTrue(lunch.waitForNonExistence(timeout: 4))
        tap("analysis.expand.餐饮")
        tap("liquid.餐饮 / Lunch")
        amount("report.total", "6.00")
        tap("report.done")
        for (button, expected) in [("analysis.child.餐饮 / Lunch", "6.00"), ("analysis.direct.餐饮", "2.00"),
                                   ("analysis.category.餐饮", "8.00")] {
            tap(button)
            amount("report.total", expected)
            tap("report.done")
        }
    }

    func testHouseholdLedger() throws {
        _ = try launchLocal()
        let server = app.textFields["welcome.server"]
        capture("首次使用")
        tap("创建家庭")
        XCTAssertFalse(app.buttons["welcome.key.toggle"].exists)
        XCTAssertFalse(app.secureTextFields["welcome.key"].exists)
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
        capture("空账本")
        tap("session.later")
        XCTAssertFalse(app.buttons["session.recovery"].exists)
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
        capture("键盘与搜索")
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
        XCTAssertTrue(app.buttons["category.交通"].waitForExistence(timeout: 5))
        capture("编辑流水")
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
        XCTAssertTrue(app.descendants(matching: .any)["family.reinvite"].waitForExistence(timeout: 6))
        revealAccountActions()
        tap("family.delete")
        XCTAssertTrue(app.buttons["确认注销"].waitForExistence(timeout: 5))
        capture("注销范围")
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
        let base = try launchLocal()
        var request = URLRequest(url: base.appendingPathComponent("api/create"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["name": "家长"])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let access = try JSONDecoder().decode(FamilyInvitation.self, from: data)

        tap("加入家庭")
        let name = app.textFields["welcome.name"]
        name.tap()
        name.typeText("Kai")
        capture("加入家庭")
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
        if !app.buttons["family.leave"].exists { app.swipeUp() }
        tap("family.leave")
        tap("确认退出")
        tap("换机恢复")
        capture("换机恢复")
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
        XCTAssertTrue(app.textFields["welcome.username"].waitForExistence(timeout: 6))
    }

    private func fill(_ identifier: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[identifier]
        XCTAssertTrue(field.waitForExistence(timeout: 8), identifier, file: file, line: line)
        field.tap()
        field.typeText(value)
    }

    private func createHome() throws {
        _ = try launchLocal()
        tap("创建家庭")
        fill("welcome.name", "Lin")
        tap("welcome.submit")
        waitForLedger()
        amount("spent", "0.00")
    }

    // 每笔流水有单独的展开或拆分按钮。仅统计 entry.<UUID> 对应的编辑入口。
    private var entryRows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier MATCHES %@", #"entry\.[0-9A-Fa-f-]{36}"#))
    }

    private func row(_ prefix: String, named text: String) -> XCUIElement {
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", prefix, text)
        return app.buttons.matching(predicate).firstMatch
    }

    func testRepeatFromSearchKeepsContextAndRequiresNewAmount() throws {
        try createHome()
        tap("session.later")
        addEntry("26.80", income: true)
        amount("income", "26.80")
        tap("book.previousMonth")
        tap("book.search")
        fill("book.query", "26.80")
        tap("book.allMonths")
        row("entry.", named: "工资").tap()
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap("category.奖金")
        XCTAssertFalse(app.buttons["editor.delete"].exists)
        tap("editor.save")
        XCTAssertTrue(app.buttons["book.oneMonth"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.textFields["book.query"].value as? String, "26.80")
        let revised = row("entry.", named: "奖金")
        XCTAssertTrue(revised.waitForExistence(timeout: 5))
        revised.swipeRight()
        tap("book.repeat")
        XCTAssertTrue(app.buttons["category.奖金"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["category.奖金"].isSelected)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        fill("editor.amount", "3.20")
        tap("editor.save")
        amount("income", "30.00")
        XCTAssertEqual(entryRows.count, 2)
    }

    func testFiltersMonthPickerAndUnsavedDraft() throws {
        try createHome()
        tap("book.firstEntry")
        fill("editor.amount", "18.20")
        tap("editor.cancel")
        capture("放弃修改确认")
        tap("继续编辑")
        XCTAssertEqual(app.textFields["editor.amount"].value as? String, "18.20")
        tap("editor.save")
        amount("spent", "18.20")
        tap("book.previousMonth")
        amount("spent", "0.00")
        tap("book.month")
        XCTAssertTrue(app.buttons["month.today"].waitForExistence(timeout: 5))
        capture("选择月份")
        tap("month.today")
        amount("spent", "18.20")
        tap("book.filter")
        tap("收入")
        XCTAssertTrue(app.staticTexts["没有匹配的明细"].waitForExistence(timeout: 4))
        tap("book.reset")
        tap("book.search")
        fill("book.query", "18.20")
        XCTAssertTrue(row("entry.", named: "餐饮").waitForExistence(timeout: 4))
        capture("按金额搜索")
        tap("book.clear")
        tap("book.search")
        amount("spent", "18.20")
        tap("book.stats")
        tap("analysis.income")
        let addIncome = app.buttons["analysis.add"]
        XCTAssertTrue(addIncome.waitForExistence(timeout: 4))
        // 小屏的空图表操作位于滚动区末尾，先滚出悬浮记账栏的遮挡范围。
        if addIncome.frame.maxY >= app.buttons["book.add"].frame.minY { app.swipeUp() }
        XCTAssertTrue(addIncome.wait(for: \.isHittable, toEqual: true, timeout: 4))
        capture("空图表")
        tap("analysis.add")
        XCTAssertTrue(app.buttons["category.工资"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["category.工资"].isSelected)
        tap("editor.cancel")
        XCTAssertTrue(app.buttons["analysis.add"].waitForExistence(timeout: 5))
    }

    // 大额使用中文货币分组，核对完整标签，避免只匹配某一段数字。
    private func assertLargeAmount() {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "¥9,999,999,999.99"),
                                              object: app.staticTexts["book.spent"])
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed)
    }

    func testLongAmountsAndDarkAppearance() throws {
        try createHome()
        addEntry("9999999999.99", income: false)
        assertLargeAmount()
        capture("长金额")
        tap("book.spent.expand")
        XCTAssertTrue(app.staticTexts["¥9,999,999,999.99"].waitForExistence(timeout: 4))
        capture("放大月支出")
        tap("完成")
        // 仅对当前测试进程指定外观和动态字号，不改动日常安装的偏好。
        app.terminate()
        app.launchArguments += ["-ledger.appearance", "dark", "-UIPreferredContentSizeCategoryName",
                                "UICTContentSizeCategoryXXXL"]
        app.launch()
        waitForLedger()
        assertLargeAmount()
        capture("深色大字号")
        tap("book.add")
        XCTAssertTrue(app.textFields["editor.amount"].waitForExistence(timeout: 5))
        tap("editor.cancel")
        assertLargeAmount()
    }

    private func tapSwitch(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // 原生 Toggle 的辅助功能包含整行和实际开关，点标签不一定切换开关。
        XCTAssertTrue(row.waitForExistence(timeout: 6), file: file, line: line)
        let control = row.switches.firstMatch
        let target = control.exists ? control : row
        if !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable, file: file, line: line)
        target.coordinate(withNormalizedOffset: CGVector(dx: control.exists ? 0.5 : 0.92, dy: 0.5)).tap()
    }

    // 先确认表单开关已切换，避免在系统仍在收展相关字段时操作下一项。
    private func changeTodoSwitch(_ id: String, to on: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.switches[id].firstMatch
        tapSwitch(toggle, file: file, line: line)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", on ? "1" : "0"),
                                                object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed, id, file: file, line: line)
    }

    func testLedgerNavigation() throws {
        try createHome()
        tap("session.later")
        capture("明细底栏")
        tap("book.stats")
        let selected = app.buttons["book.stats"]
        XCTAssertTrue(selected.isSelected)
        let todo = app.buttons["book.todos"]
        let ai = app.buttons["book.ai"]
        XCTAssertEqual(todo.frame.midY, ai.frame.midY, accuracy: 2)
        XCTAssertGreaterThan(todo.frame.minX, app.buttons["book.assets"].frame.maxX)
        XCTAssertGreaterThanOrEqual(ai.frame.minX, todo.frame.maxX)
        tap("book.ai")
        XCTAssertTrue(app.alerts["功能开发中"].waitForExistence(timeout: 4))
        tap("知道了")
        XCTAssertTrue(selected.isSelected)
        tap("book.todos")
        tap("todo.close")
        XCTAssertTrue(selected.isSelected)
        tap("book.add")
        tap("editor.cancel")
        XCTAssertTrue(selected.isSelected)
        tap("book.budget")
        tap("book.assets")
        capture("资产底栏")
        tap("book.details")
        XCTAssertTrue(app.buttons["book.details"].isSelected)
    }

    func testTodoQuarterlyPayment() throws {
        try createHome()
        tap("session.later")
        quarterlyPayment()
    }

    func testLocalQuarterlyPayment() {
        startOnDevice()
        quarterlyPayment()
    }

    private func quarterlyPayment() {
        tap("book.todos")
        tap("todo.add")
        tap("todo.repeat")
        tap("每季度")
        changeTodoSwitch("todo.remind", to: false)
        changeTodoSwitch("todo.record", to: true)
        // 金额行位于第二个分组后。先使其进入可见区，防止输入标题后键盘遮住懒加载的行。
        let amountField = app.textFields["todo.amount"]
        if !amountField.exists || !amountField.isHittable { app.swipeUp() }
        fill("todo.amount", "900")
        if !app.textFields["todo.title"].isHittable { app.swipeDown() }
        fill("todo.title", "停车费")
        capture("季度待办设置")
        tap("todo.save")
        let action = app.buttons["todo.quick"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        XCTAssertTrue(action.label.contains("900.00"))
        capture("待缴停车费")
        action.tap()
        XCTAssertTrue(app.buttons["todo.bill"].waitForExistence(timeout: 8))
        capture("完成并记账")
        tap("已完成")
        XCTAssertTrue(app.staticTexts["停车费"].waitForExistence(timeout: 5))
        tap("周期管理")
        tap("管理停车费")
        tap("暂停重复")
        XCTAssertTrue(app.staticTexts["已暂停"].waitForExistence(timeout: 5))
        tap("管理停车费")
        tap("恢复重复")
        XCTAssertTrue(app.staticTexts["已暂停"].waitForNonExistence(timeout: 5))
        tap("待处理")
        XCTAssertTrue(app.buttons["todo.early"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["todo.quick"].exists)
        tap("todo.close")
        amount("spent", "900.00")
    }

    func testEntryCorrectionsAndHiddenAmounts() throws {
        try createHome()
        tap("session.later")
        tap("book.nextMonth")
        tap("book.add")
        tap("editor.today")
        fill("editor.amount", "16.05")
        tap("category.交通")
        let income = app.buttons["editor.income"]
        let position = income.frame.midY
        tap("editor.income")
        XCTAssertTrue(income.isSelected)
        tap("category.奖金")
        tap("editor.expense")
        XCTAssertTrue(app.buttons["editor.expense"].isSelected)
        XCTAssertTrue(app.buttons["category.交通"].isSelected)
        XCTAssertTrue(income.isHittable)
        XCTAssertEqual(income.frame.midY, position, accuracy: 1)
        tap("editor.income")
        XCTAssertTrue(income.isSelected)
        XCTAssertTrue(app.buttons["category.奖金"].isSelected)
        XCTAssertEqual(app.textFields["editor.amount"].value as? String, "16.05")
        tap("收起键盘")
        let note = app.descendants(matching: .any)["editor.note"].firstMatch
        note.tap()
        note.typeText("Lin · " + String(repeating: "lunch ", count: 10))
        tap("editor.save")
        amount("income", "16.05")
        let expand = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryNote.'")).firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 4))
        expand.tap()
        XCTAssertEqual(expand.value as? String, "已展开")
        XCTAssertFalse(app.buttons["editor.save"].exists)
        capture("原位展开备注")
        row("entry.", named: "奖金").tap()
        tap("category.工资")
        tap("editor.more")
        tap("还原本次修改")
        XCTAssertTrue(app.buttons["category.奖金"].isSelected)
        XCTAssertFalse(app.buttons["editor.more"].exists)
        tap("editor.cancel")
        tap("book.family")
        let toggle = app.switches["family.hideAmounts"].firstMatch
        // 创建者有邀请和恢复区，设备设置可能还没进入系统列表的加载范围。
        func changePrivacy() {
            XCTAssertTrue(app.buttons["family.done"].waitForExistence(timeout: 6))
            for _ in 0..<3 {
                if toggle.exists && toggle.isHittable { break }
                app.swipeUp()
            }
            tapSwitch(toggle)
        }
        changePrivacy()
        XCTAssertEqual(toggle.value as? String, "1")
        capture("设备金额隐私")
        tap("family.done")
        XCTAssertTrue(app.staticTexts["book.income"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["book.income"].label.contains("16.05"))
        XCTAssertFalse(row("entry.", named: "奖金").label.contains("16.05"))
        XCTAssertTrue(row("entry.", named: "奖金").label.contains("金额已隐藏"))
        XCTAssertFalse(app.buttons["book.composition"].exists)
        let detail = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry.detail.'")).firstMatch
        detail.tap()
        XCTAssertTrue(app.staticTexts["记账日"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '16.05'")).firstMatch.exists)
        capture("首页金额隐藏")
        app.terminate()
        app.launch()
        waitForLedger()
        XCTAssertEqual(app.staticTexts["book.income"].label, "金额已隐藏")
        tap("book.family")
        changePrivacy()
        tap("family.done")
        amount("income", "16.05")
    }

    // 仅本机验收服务的探针路径注入故障。取消后手动重试，写入响应丢失时自动只读核对。
    func testFirstLoadAndLostWriteRecovery() async throws {
        let base = try launchLocal()
        let server = app.textFields["welcome.server"]
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        server.typeText("/probe")
        XCTAssertEqual(server.value as? String, base.absoluteString + "/probe")
        tap("创建家庭")
        fill("welcome.name", "Test")
        tap("welcome.submit")
        XCTAssertTrue(app.buttons["book.cancelRead"].waitForExistence(timeout: 5))
        capture("慢读取")
        tap("book.cancelRead")
        tap("book.reload")
        waitForLedger()
        tap("session.later")
        tap("book.add")
        fill("editor.amount", "7.25")
        tap("editor.save")
        let button = app.buttons["editor.save"]
        let saving = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '正在保存' AND enabled == false"),
                                                object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [saving], timeout: 4), .completed)
        capture("慢保存")
        amount("spent", "7.25")
        XCTAssertFalse(app.buttons["editor.verify"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(entryRows.count, 1)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.buttons["book.retry"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.alerts.firstMatch.exists, "保留本机数据时不应有重复的错误弹窗")
        amount("spent", "7.25")
        capture("保留上次同步")
        var reconnect = URLRequest(url: base.appendingPathComponent("probe/reconnect"))
        reconnect.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: reconnect)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap("book.retry")
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                 object: app.buttons["book.retry"])
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 6), .completed)
        amount("spent", "7.25")
    }

    // 从自动聚焦直接输入，逐位核对原文，避免金额相同的尾零被格式化丢失。
    func testAmountTypingAndCorrection() throws {
        try createHome()
        tap("session.later")
        tap("book.add")
        let field = app.textFields["editor.amount"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        let delete = XCUIKeyboardKey.delete.rawValue
        field.typeText("1")
        field.typeText(delete)
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        XCTAssertFalse(app.staticTexts["editor.amountError"].exists)
        for (key, expected) in [("6", "6"), ("0", "60"), ("0", "600"), (delete, "60"),
                                (".", "60."), ("50", "60.50"), ("1", "60.501")] {
            field.typeText(key)
            XCTAssertEqual(field.value as? String, expected)
        }
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        field.typeText(delete)
        tap("收起键盘")
        XCTAssertEqual(field.value as? String, "60.50")
        tap("editor.save")
        amount("spent", "60.50")

        tap("book.budget")
        tap("budget.total")
        let budget = app.textFields["budget.amount"]
        XCTAssertTrue(budget.waitForExistence(timeout: 5))
        budget.typeText("160.50")
        XCTAssertEqual(budget.value as? String, "160.50")
        tap("budget.save")
        amount("budget.remaining", "100.00")
    }

    func testConditionalGuidanceWithoutPermanentControls() throws {
        try createHome()
        tap("session.later")
        XCTAssertFalse(app.buttons["book.spent.expand"].exists)
        app.buttons["book.manage"].press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["管理账本"].waitForExistence(timeout: 5))
        capture("长按查看账本")
        tap("管理账本")
        // 等待上下文菜单退出和账本面板呈现完成，避免点到转场中的完成按钮。
        let done = app.buttons["books.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        tap("book.add")
        fill("editor.amount", "0")
        let reason = app.staticTexts["editor.amountError"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(reason.label.contains("大于零"))
        let field = app.textFields["editor.amount"]
        field.typeText(".123")
        XCTAssertTrue(reason.label.contains("小数"))
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        tap("editor.save")
        amount("spent", "0.12")
        tap("book.assets")
        let message = NSPredicate(format: "label CONTAINS '笔流水未关联账户'")
        XCTAssertTrue(app.staticTexts.matching(message).firstMatch.waitForExistence(timeout: 6))
        capture("没有关联账户")
        tap("book.budget")
        tap("budget.add")
        fill("budget.amount", "130")
        tap("budget.save")
        XCTAssertTrue(app.staticTexts["budget.categoryOnly"].waitForExistence(timeout: 5))
        capture("只有分类限额")
        tap("budget.total")
        fill("budget.amount", "100")
        tap("budget.save")
        amount("budget.remaining", "99.88")
        let review = app.buttons["budget.checkLimits"]
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        if !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.label.contains("30.00"))
        review.tap()
        app.swipeUp()
        capture("核对限额差额")
        XCTAssertTrue(app.staticTexts["这是限额之间的差额，不代表实际消费超支。"].isHittable)
    }

    func testReviewExcludedAccountAndOverpayment() throws {
        try createHome()
        tap("book.assets")
        tap("assets.add")
        fill("account.name", "Cash")
        fill("account.opening", "200")
        tap("收起键盘")
        let included = app.switches["account.included"].firstMatch
        // 小屏上账户类型可能占满首屏，先让表单加载下方的开关行。
        if !included.exists { app.swipeUp() }
        tapSwitch(included)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        capture("不计入影响")
        // 部分系统将确认按钮的标签也暴露为嵌套按钮，只在当前警告内定位并核对动作。
        let exclude = app.alerts["不计入家庭总额？"].buttons["account.confirmExclusion"].firstMatch
        XCTAssertEqual(exclude.label, "确认不计入")
        exclude.tap()
        tap("account.save")
        tap("assets.reviewInclusion")
        row("assets.include.", named: "Cash").tap()
        tapSwitch(included)
        tap("account.save")
        amount("assets.net", "200.00")
        tap("assets.add")
        tap("account.kind.credit")
        fill("account.name", "Card")
        fill("account.opening", "80")
        tap("account.save")
        amount("assets.net", "120.00")
        tap("assets.transfer")
        fill("movement.amount", "100")
        tap("movement.save")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        capture("超额还款确认")
        let approve = app.alerts.firstMatch.buttons["movement.confirmOverpayment"].firstMatch
        XCTAssertEqual(approve.label, "确认还款")
        approve.tap()
        amount("assets.net", "120.00")
        amount("assets.debt", "0.00")
        tap("book.details")
        amount("spent", "0.00")
    }

    // 先以唯一一笔的大额选点进入月图，再向两个方向拖过零值日期。
    func testChartScrubbingAndSearchReentry() throws {
        try createHome()
        tap("session.later")
        addEntry("9999999999.99", income: false)
        assertLargeAmount()
        tap("book.stats")
        let highlight = app.staticTexts["analysis.highlight"]
        XCTAssertTrue(highlight.waitForExistence(timeout: 6))
        XCTAssertTrue(highlight.label.contains("9,999,999,999.99"))
        let initial = highlight.label
        let top = highlight.frame.minY

        // 相对读数上方的绘图区定位，避开左侧金额轴和底部日期轴。
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let left = origin.withOffset(CGVector(dx: app.frame.width * 0.43, dy: top - 78))
        let right = origin.withOffset(CGVector(dx: app.frame.width * 0.75, dy: top - 78))
        left.press(forDuration: 0.08, thenDragTo: right)
        let end = highlight.label
        right.press(forDuration: 0.08, thenDragTo: left)
        XCTAssertNotEqual(highlight.label, end)
        XCTAssertTrue(end != initial || highlight.label != initial)
        XCTAssertEqual(highlight.frame.minY, top, accuracy: 2)
        capture("长金额拖动读数")
        tap("analysis.bar")
        XCTAssertTrue(app.buttons["analysis.clearPoint"].isHittable)
        tap("analysis.clearPoint")
        XCTAssertFalse(highlight.exists)

        tap("book.details")
        tap("book.search")
        tap("book.search")
        tap("book.search")
        let input = app.textFields["book.query"]
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        input.typeText("9999999999.99")
        XCTAssertTrue(row("entry.", named: "餐饮").waitForExistence(timeout: 5))
        tap("book.search")
        assertLargeAmount()
    }

    // 两类日期弹层共享外观。取消保留原周期，回到今天只更新当前查询。
    func testPeriodSheetsPreserveSelectionOnCancel() throws {
        try createHome()
        tap("book.budget")
        tap("budget.year")
        tap("budget.previous")
        let year = app.buttons["budget.current"]
        let previousYear = year.label
        tap("budget.current")
        XCTAssertTrue(app.navigationBars["选择年份"].waitForExistence(timeout: 5))
        capture("选择年份")
        tap("取消")
        XCTAssertEqual(year.label, previousYear)
        tap("book.stats")
        tap("analysis.day")
        let day = app.buttons["analysis.current"]
        let previousDay = day.label
        tap("analysis.current")
        XCTAssertTrue(app.navigationBars["选择日期"].waitForExistence(timeout: 5))
        capture("选择日期")
        tap("取消")
        XCTAssertEqual(day.label, previousDay)
        tap("analysis.current")
        tap("periodPicker.today")
        XCTAssertNotEqual(day.label, previousDay)
        XCTAssertFalse(app.buttons["analysis.today"].exists)
    }

    // 翻动封面只切换可用账本。金额应随选中对象恢复，点封面仍可进入管理。
    func testBookCoverPaging() throws {
        try createHome()
        tap("session.later")
        addEntry("16.80", income: false)
        amount("spent", "16.80")
        tap("book.manage")
        capture("单账本管理")
        tap("books.add")
        tap("books.icon.旅行")
        tap("books.save")
        let trip = row("books.choose.", named: "旅行账本")
        XCTAssertTrue(trip.waitForExistence(timeout: 6))
        trip.tap()
        amount("spent", "0.00")
        let travelCover = row("book.cover.", named: "旅行账本")
        XCTAssertTrue(travelCover.waitForExistence(timeout: 5))
        travelCover.swipeRight()
        amount("spent", "16.80")
        XCTAssertTrue(app.buttons["book.manage"].label.contains("家庭账本"))
        capture("首页横滑切换")
        let homeCover = row("book.cover.", named: "家庭账本")
        homeCover.swipeLeft()
        amount("spent", "0.00")
        XCTAssertTrue(app.buttons["book.manage"].label.contains("旅行账本"))
        travelCover.tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 5))
        XCTAssertTrue(trip.isSelected)
        tap("books.done")
        amount("spent", "0.00")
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
        XCTAssertTrue(app.buttons["budget.total"].waitForExistence(timeout: 5))
        capture("空预算")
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
        tap("budget.daily.info")
        XCTAssertTrue(app.staticTexts["budget.daily.explanation"].waitForExistence(timeout: 5))
        tap("budget.daily.info")
        XCTAssertFalse(app.staticTexts["budget.daily.explanation"].exists)
        tap("budget.next")
        tap("budget.preview")
        // LabeledContent 的读屏标签同时包含名称和金额。
        for (name, amount) in [("分类限额合计", "20.00"), ("总预算", "100.00"), ("餐饮", "20.00")] {
            let label = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, amount)
            XCTAssertTrue(app.staticTexts.matching(label).firstMatch.waitForExistence(timeout: 5))
        }
        capture("预算预览")
        tap("budget.preview")
        tap("budget.copy")
        XCTAssertTrue(app.descendants(matching: .any)["budget.copied"].waitForExistence(timeout: 3))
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
        tap("month.today")
        tap("analysis.day")
        amount("analysis.total", "27.50")
        tap("analysis.week")
        amount("analysis.total", "27.50")
        tap("analysis.average.info")
        XCTAssertTrue(app.staticTexts["analysis.average.explanation"].waitForExistence(timeout: 5))
        tap("analysis.average.info")
        XCTAssertFalse(app.staticTexts["analysis.average.explanation"].exists)
        tap("analysis.list")
        XCTAssertTrue(app.descendants(matching: .any)["analysis.point.0"].waitForExistence(timeout: 5))
        capture("趋势清单")
        tap("analysis.bar")
        tap("analysis.year")
        amount("analysis.total", "27.50")
        XCTAssertTrue(app.staticTexts["analysis.highlight"].label.contains("27.50"))
        capture("年度柱状图")
        tap("analysis.inspectPoint")
        amount("report.total", "27.50")
        capture("图表选点明细")
        tap("report.done")
        tap("analysis.clearPoint")
        XCTAssertFalse(app.staticTexts["analysis.highlight"].exists)
        tap("analysis.allEntries")
        amount("report.total", "27.50")
        row("entry.", named: "餐饮").tap()
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tap("editor.cancel")
        tap("report.done")
        tap("analysis.income")
        amount("analysis.total", "0.00")
        tap("analysis.opposite")
        amount("analysis.total", "27.50")
        app.swipeUp()
        XCTAssertTrue(app.buttons["analysis.category.餐饮"].waitForExistence(timeout: 6))
        capture("分类排行")
        tap("analysis.category.餐饮")
        amount("report.total", "27.50")
        capture("分析明细")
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
        tap("books.archived")
        XCTAssertTrue(trip.waitForExistence(timeout: 5))
        capture("归档账本")
        tap("books.done")
        amount("spent", "0.00")
    }

    func testAccountTransferAdjustmentAndLinkedSpending() throws {
        try createHome()
        tap("book.assets")
        XCTAssertTrue(app.buttons["assets.add"].waitForExistence(timeout: 5))
        capture("空资产")
        tap("assets.add")
        fill("account.name", "Wallet")
        fill("account.opening", "500")
        tap("account.save")
        amount("assets.net", "500.00")
        tap("assets.add")
        tap("account.kind.credit")
        fill("account.name", "Card")
        fill("account.opening", "80")
        XCTAssertTrue(app.textFields["account.opening"].isHittable)
        capture("添加信用卡")
        tap("account.openingHelp")
        XCTAssertTrue(app.staticTexts["account.openingExplanation"].waitForExistence(timeout: 5))
        tap("account.openingHelp")
        XCTAssertFalse(app.staticTexts["account.openingExplanation"].exists)
        tap("account.save")
        amount("assets.net", "420.00")
        amount("assets.debt", "80.00")
        tap("assets.transfer")
        tap("movement.fillDebt")
        XCTAssertEqual(app.textFields["movement.amount"].value as? String, "80.00")
        tap("movement.fillDebt")
        fill("movement.amount", "20")
        tap("movement.swap")
        XCTAssertTrue(app.buttons["movement.from"].label.contains("Card"))
        tap("movement.swap")
        XCTAssertTrue(app.buttons["movement.from"].label.contains("Wallet"))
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

extension LedgerFlowTests {
    // 新账号在本机记账，先取消一次，确认后再到两个空间分别核对。
    func testDeviceAndCopyConfirmation() throws {
        _ = try registerPersonal()
        tap("book.family")
        tap("space.local")
        waitForLedger()
        addEntry("12.36", income: false)
        amount("spent", "12.36")
        tap("book.family")
        tap("space.cloud")
        waitForLedger()
        amount("spent", "0.00")
        tap("book.family")
        app.swipeUp()
        tap("account.security")
        XCTAssertTrue(app.staticTexts["当前设备"].waitForExistence(timeout: 6))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["个人设置"].waitForExistence(timeout: 5))
        if !app.buttons["copy.open"].exists || !app.buttons["copy.open"].isHittable { app.swipeUp() }
        tap("copy.open")
        tap("copy.source")
        app.swipeUp()
        tap("copy.cancel")
        tap("copy.source")
        app.swipeUp()
        capture("本机复制范围")
        tap("copy.confirm")
        tap("确认上传并复制")
        XCTAssertTrue(app.staticTexts["复制完成，已保留本机原件"].waitForExistence(timeout: 8))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("space.local")
        waitForLedger()
        amount("spent", "12.36")
    }

    func testNonFinancialFamilyTasks() async throws {
        let server = try registerPersonal()
        func call(_ path: String, token: String? = nil, body: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: server.appendingPathComponent("api/" + path))
            if let body {
                request.httpMethod = "POST"
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let host = try await call("create", body: ["name": "房主"])
        let token = try XCTUnwrap(host["token"] as? String)
        let family = try await call("family", token: token)
        let profile = try XCTUnwrap(family["profile"] as? [String: Any])
        let revision = try XCTUnwrap(profile["revision"] as? String)
        let invite = try await call("invite", token: token, body: ["revision": revision, "permissions": ["todos"]])
        tap("book.family")
        tap("space.join")
        fill("space.name", "Guest")
        let code = app.secureTextFields["space.code"]
        code.tap()
        code.typeText(try XCTUnwrap(invite["code"] as? String))
        tap("space.confirm")
        XCTAssertTrue(app.navigationBars["加入家庭"].waitForNonExistence(timeout: 20))
        XCTAssertTrue(app.buttons["book.todos"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["book.add"].exists)
        XCTAssertFalse(app.buttons["book.manage"].exists)
        capture("仅生活待办的家庭")
        tap("book.family")
        tap("family.manage")
        XCTAssertFalse(app.textFields["profile.title"].exists)
        XCTAssertFalse(app.buttons["family.inviteScope"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap("family.done")
        tap("book.todos")
        tap("todo.add")
        XCTAssertFalse(app.switches["todo.record"].exists)
        // 系统授权和送达由独立通知用例覆盖，此处只创建无提醒的普通事项。
        changeTodoSwitch("todo.remind", to: false)
        let title = "散步"
        fill("todo.title", title)
        XCTAssertEqual(app.textFields["todo.title"].value as? String, title)
        tap("todo.save")
        XCTAssertTrue(app.navigationBars["新建待办"].waitForNonExistence(timeout: 10))
        // 从创建者的会话独立核对，区分保存失败、权限变化和待办列表未刷新。
        let saved = try await call("workspace", token: token)
        let todos = try XCTUnwrap(saved["todos"] as? [String: Any])
        let plans = try XCTUnwrap(todos["plans"] as? [[String: Any]])
        XCTAssertEqual(plans.count, 1)
        let spec = try XCTUnwrap(plans.first?["spec"] as? [String: Any])
        XCTAssertEqual(spec["title"] as? String, title)
        XCTAssertTrue(app.buttons["todo.close"].waitForExistence(timeout: 8))
        let quick = app.buttons["todo.quick"].firstMatch
        XCTAssertTrue(quick.waitForExistence(timeout: 12))
        XCTAssertTrue(quick.label.contains(title), quick.label)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        // 重新启动同一受限会话，辅助字号下仍可刷新和退出家庭页。
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let refresh = app.buttons["family.refreshAccess"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        if !refresh.isHittable { app.swipeUp() }
        XCTAssertTrue(refresh.isHittable)
        XCTAssertGreaterThanOrEqual(refresh.frame.height, 44)
        refresh.tap()
        XCTAssertFalse(app.buttons["book.add"].exists)
        tap("book.family")
        XCTAssertTrue(app.buttons["family.done"].waitForExistence(timeout: 8))
        tap("family.done")
    }
}

extension LedgerFlowTests {
    func testHouseholdProfileAndInvitationScope() throws {
        try createLinkedFamily()
        tap("book.family")
        tap("family.manage")
        let title = app.textFields["profile.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        tap("profile.avatar")
        tap("树叶")
        title.tap()
        title.typeText("Sun")
        tap("profile.save")
        XCTAssertTrue(app.navigationBars["我的家庭"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["family.manage"].label.contains("Sun"))
        tap("family.manage")
        app.swipeUp()
        tap("family.inviteScope")
        tap("grant.none")
        let todo = app.switches["grant.todos"]
        XCTAssertTrue(todo.waitForExistence(timeout: 6))
        todo.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        capture("邀请权限")
        tap("grant.save")
        tap("确认授权")
        XCTAssertTrue(app.navigationBars["资料与权限"].waitForExistence(timeout: 8))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["新成员权限 · 生活待办"].waitForExistence(timeout: 5))
        tap("family.done")
        waitForLedger()
        XCTAssertTrue(app.buttons["book.manage"].label.contains("家庭账本"))
        XCTAssertFalse(app.buttons["book.manage"].label.contains("Sun"))
    }
}
