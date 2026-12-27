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
        let text = app.staticTexts["book." + key]
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", expected)
        let shown = XCTNSPredicateExpectation(predicate: predicate, object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed, file: file, line: line)
        XCTAssertEqual(text.label.filter { $0.isNumber || $0 == "." }, expected, file: file, line: line)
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

    func testHouseholdLedger() throws {
        _ = try launchLocal()
        let server = app.textFields["welcome.server"]
        let name = app.textFields["welcome.name"]
        name.tap()
        name.typeText("Lin")
        tap("welcome.submit")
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
        XCTAssertTrue(app.staticTexts["没有匹配的明细"].waitForExistence(timeout: 5))
        tap("book.search")
        tap("book.previousMonth")
        amount("spent", "0.00")
        tap("book.nextMonth")
        amount("spent", "12.30")

        // 重新启动后必须从钥匙串恢复登录并读取服务器的数据。
        app.terminate()
        app.launch()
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
        tap("family.delete")
        tap("确认注销")
        XCTAssertTrue(server.waitForExistence(timeout: 6))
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
        amount("spent", "7.01")
        tap("book.family")
        tap("移除")
        tap("确认移除")
        let delete = app.buttons["family.delete"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: delete)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
        tap("family.delete")
        tap("确认注销")
        XCTAssertTrue(app.textFields["welcome.name"].waitForExistence(timeout: 6))
    }
}
