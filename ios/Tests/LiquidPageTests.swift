import XCTest
@testable import FamilyLedger

final class LiquidPageTests: XCTestCase {
    func testNestedAllocationAndReturn() {
        var draft = SplitDraft(total: 10000, parts: nil, budget: true)
        for key in ["餐饮", "餐饮 / 午餐", "餐饮 / 晚餐", "交通"] { draft.add(key) }
        draft.inputs["餐饮"] = "60"
        draft.inputs["餐饮 / 午餐"] = "25"
        draft.fill("餐饮 / 晚餐")
        XCTAssertEqual(draft.amount("餐饮 / 晚餐"), 3500)
        XCTAssertEqual(draft.balance, 4000)
        XCTAssertFalse(draft.canDivide)
        draft.fill("交通")
        XCTAssertEqual(draft.result?.map(\.amount), [6000, 2500, 3500, 4000])
        draft.inputs["餐饮 / 午餐"] = "25.01"
        XCTAssertEqual(draft.overdrawn, "餐饮")
        XCTAssertNil(draft.result)
        draft.remove("餐饮")
        XCTAssertEqual(draft.balance, -1)
        XCTAssertNil(draft.result)
        draft.remove("交通")
        XCTAssertEqual(draft.balance, 3999)
        XCTAssertNotNil(draft.result)
    }

    func testMemberIdentityAndScope() throws {
        let day = "2026-05-31"
        let period = try XCTUnwrap(ReportPeriod(.month, containing: XCTUnwrap(LedgerDate.date(day))))
        let a = UUID().uuidString, b = UUID().uuidString
        func make(_ member: String?, _ amount: Int) -> Entry {
            Entry(id: UUID().uuidString, amount: amount, kind: "expense", category: "餐饮", date: day,
                  note: "", author: member == nil ? "已退出成员" : "小林", memberId: member)
        }
        var split = make(a, 1200)
        split.splits = [EntrySplit(category: "餐饮", amount: 500), EntrySplit(category: "交通", amount: 700)]
        let entries = [split, make(a, 800), make(b, 1300), make(nil, 700)]
        let report = AnalysisReport(entries: entries, period: period, expense: true)
        let groups = MemberContribution.summarize(report)
        XCTAssertEqual(groups.map(\.amount), [2000, 1300, 700])
        XCTAssertEqual(groups.first?.share, 0.5)
        XCTAssertEqual(groups.first?.count, 2)
        XCTAssertNotEqual(groups[0].title, groups[1].title)
        let detail = ReportDetail(period: period, category: nil, expense: true, memberKey: a)
        XCTAssertEqual(detail.records(in: entries), Array(entries.prefix(2)))
        XCTAssertNil(split.snapshotValue.memberId)
        XCTAssertFalse(make("bad", 100).validFields)
    }

    func testAssetCompositionUsesSignsAndInclusion() {
        let accounts = [
            LedgerAccount(name: "现金", kind: "cash", opening: 50000),
            LedgerAccount(name: "归档", kind: "credit", opening: 6000, archived: true),
            LedgerAccount(name: "贷款", kind: "loan", opening: -10000),
            LedgerAccount(name: "不计入", kind: "cash", opening: 22000, included: false)
        ]
        let transfer = LedgerMovement(kind: "transfer", accountId: accounts[0].id, toAccountId: accounts[2].id,
                                      amount: 4000, date: "2026-06-01", note: "")
        let summary = AssetSummary(accounts: accounts, entries: [], movements: [transfer])
        XCTAssertEqual(summary.net, 46000)
        XCTAssertEqual(summary.contributors(accounts: accounts, debt: false).map(\.amount), [46000, 6000])
        XCTAssertEqual(summary.contributors(accounts: accounts, debt: true).map(\.amount), [6000])
    }
}
