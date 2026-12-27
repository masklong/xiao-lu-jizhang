import XCTest
@testable import FamilyLedger

final class AssetBalanceTests: XCTestCase {
    private let family = LedgerBook(name: "家庭", icon: "house.fill", primary: true)
    private let travel = LedgerBook(name: "旅行", icon: "airplane", archived: true)
    private let cash = LedgerAccount(name: "现金", kind: "cash", opening: 10_000)
    private let card = LedgerAccount(name: "信用卡", kind: "credit", opening: -4_000)
    private let spare = LedgerAccount(name: "零钱", kind: "wallet", opening: 2_000, included: false)

    private func item(_ book: LedgerBook, _ account: LedgerAccount?, amount: Int, date: String) -> Entry {
        Entry(id: UUID().uuidString, amount: abs(amount), kind: amount > 0 ? "income" : "expense",
              category: "其他", date: date, note: "", author: "家人", revision: 1,
              bookId: book.id, accountId: account?.id)
    }

    private func transfer(_ source: LedgerAccount, _ destination: LedgerAccount, _ amount: Int) -> LedgerMovement {
        LedgerMovement(kind: "transfer", accountId: source.id, toAccountId: destination.id,
                       amount: amount, date: "2026-03-03", note: "", revision: 1)
    }

    func testSignedAmountsUseExactCentsAndRejectRounding() {
        XCTAssertEqual(AssetBalance.signed(" 0,01 ", negative: true), -1)
        XCTAssertEqual(AssetBalance.signed("0", negative: false), 0)
        XCTAssertEqual(AssetBalance.signed("0.00", negative: true), 0)
        XCTAssertEqual(AssetBalance.signed("9999999999.99", negative: true), -999_999_999_999)
        for invalid in ["", ".05", "1.234", "0.000", "-100", "10000000000.00"] {
            XCTAssertNil(AssetBalance.signed(invalid, negative: false))
        }
    }

    func testAdjustmentUsesSnapshotAndRejectsZeroOrOverflow() {
        let payment = AssetBalance.adjustment(from: -1_203, to: -501)
        XCTAssertEqual(payment?.amount, 702)
        XCTAssertEqual(payment?.before, -1_203)
        XCTAssertEqual(AssetBalance.adjustment(from: 123, to: -1)?.amount, -124)
        XCTAssertNil(AssetBalance.adjustment(from: 0, to: 0))
        XCTAssertNil(AssetBalance.adjustment(from: 1, to: -999_999_999_999))
        XCTAssertNil(AssetBalance.adjustment(from: Decimal(Int.max), to: 0))
    }

    func testSharedAccountIncludesArchivedBookButNotUnlinkedEntries() {
        let entries = [
            item(family, cash, amount: 10_011, date: "2026-03-12"),
            item(travel, cash, amount: -1_230, date: "2026-01-01"),
            item(family, nil, amount: 30_000, date: "2026-02-01"),
            item(family, spare, amount: -200, date: "2026-02-02")
        ]
        let summary = AssetSummary(accounts: [cash, spare], entries: entries, movements: [])
        XCTAssertEqual(summary.assets, 18_781)
        XCTAssertEqual(summary.net, 18_781)
        XCTAssertEqual(summary.balances[spare.id], 1_800)
        XCTAssertEqual(summary.trend.map(\.id), ["2026-01", "2026-03"])
        XCTAssertEqual(summary.trend.map(\.amount), [8_770, 18_781])
        XCTAssertEqual(AssetBalance.total(for: cash, entries: entries, movements: []), 18_781)
        let activity = AssetActivity.history(for: cash, entries: entries, movements: [],
                                             books: [family, travel], accounts: [cash, spare])
        XCTAssertEqual(activity.map(\.amount), [10_011, -1_230])
        XCTAssertTrue(activity.last?.caption.contains("旅行") == true)
        XCTAssertTrue(activity.allSatisfy { $0.movement == nil })
    }

    func testRepaymentReducesBothAssetsAndDebtWithoutChangingNet() {
        let repayment = transfer(cash, card, 3_999)
        let summary = AssetSummary(accounts: [cash, card], entries: [], movements: [repayment])
        XCTAssertEqual(summary.assets, 6_001)
        XCTAssertEqual(summary.debt, 1)
        XCTAssertEqual(summary.net, 6_000)
        XCTAssertEqual(summary.trend.last?.amount, 6_000)
        XCTAssertEqual(summary.assetTrend.last?.amount, 6_001)
        XCTAssertEqual(summary.debtTrend.last?.amount, 1)
        for (account, expected) in [(cash, -3_999), (card, 3_999)] {
            let activity = AssetActivity.history(for: account, entries: [], movements: [repayment],
                                                 books: [], accounts: [cash, card])
            XCTAssertEqual(activity.count, 1)
            XCTAssertEqual(activity.first?.movement, repayment)
            XCTAssertEqual(activity.first?.amount, Decimal(expected))
        }
        let afterUndo = AssetSummary(accounts: [cash, card], entries: [], movements: [])
        XCTAssertEqual(afterUndo.assets, 10_000)
        XCTAssertEqual(afterUndo.debt, 4_000)
        XCTAssertEqual(afterUndo.net, 6_000)
    }

    func testArchivedAccountsRetainContributionAndTransfersRespectExclusions() {
        var archived = cash
        archived.archived = true
        let correction = LedgerMovement(kind: "adjustment", accountId: cash.id, amount: -456,
                                        date: "2026-02-02", note: "盘点", revision: 1)
        let movements = [transfer(cash, spare, 1_500), correction]
        let summary = AssetSummary(accounts: [archived, spare], entries: [], movements: movements)
        XCTAssertEqual(summary.balances[spare.id], 3_500)
        XCTAssertEqual(summary.assets, 8_044)
        XCTAssertEqual(summary.trend.map(\.amount), [9_544, 8_044])
        XCTAssertEqual(AssetBalance.total(for: archived, entries: [], movements: movements), 8_044)
        XCTAssertEqual(summary.composition.map(\.id), ["cash"])
    }

    func testCompositionUsesBalanceSignAndCombinesMatchingKinds() {
        let second = LedgerAccount(name: "备用金", kind: "cash", opening: 5_000)
        let movements = [transfer(cash, card, 4_500)]
        let summary = AssetSummary(accounts: [cash, second, card], entries: [], movements: movements)
        XCTAssertEqual(summary.debt, 0)
        XCTAssertEqual(summary.composition.map(\.id), ["cash", "credit"])
        XCTAssertEqual(summary.composition.map(\.amount), [10_500, 500])
        XCTAssertEqual(summary.net, 11_000)
    }

    func testDebtCompositionUsesNegativeBalancesWithoutOffsettingSameKind() {
        var archivedCard = card
        archivedCard.archived = true
        let accounts = [
            archivedCard,
            LedgerAccount(name: "副卡", kind: "credit", opening: -1_000),
            LedgerAccount(name: "溢缴卡", kind: "credit", opening: 150),
            LedgerAccount(name: "透支", kind: "bank", opening: -200),
            LedgerAccount(name: "贷款", kind: "loan", opening: -10_000),
            LedgerAccount(name: "不计入", kind: "loan", opening: -30_000, included: false)
        ]
        let summary = AssetSummary(accounts: accounts, entries: [], movements: [])
        XCTAssertEqual(summary.debtComposition.map(\.id), ["loan", "credit", "bank"])
        XCTAssertEqual(summary.debtComposition.map(\.amount), [10_000, 5_000, 200])
        XCTAssertEqual(summary.debt, 15_200)
        XCTAssertEqual(summary.assets, 150)
        XCTAssertEqual(summary.net, -15_050)
        XCTAssertTrue(summary.debtTrend.isEmpty)
    }

    func testMonthlyTrendsReclassifyBalancesAtZeroAcrossBooks() {
        let entries = [
            item(family, spare, amount: -111, date: "2026-04-02"),
            item(family, card, amount: -1_499, date: "2026-02-28"),
            item(travel, cash, amount: -999, date: "2026-02-03"),
            item(family, card, amount: 5_001, date: "2026-01-07"),
            item(travel, cash, amount: 2_999, date: "2026-01-12"),
            item(family, cash, amount: -12_000, date: "2026-01-02")
        ]
        let movements = [transfer(cash, card, 600), transfer(spare, cash, 501)]
        let summary = AssetSummary(accounts: [cash, card, spare], entries: entries, movements: movements)
        // 一月两账户均为正，二月现金清零，三月还款后信用卡转正、现金转负。
        XCTAssertEqual(summary.assetTrend.map(\.id), ["2026-01", "2026-02", "2026-03"])
        XCTAssertEqual(summary.debtTrend.map(\.id), summary.assetTrend.map(\.id))
        XCTAssertEqual(summary.assetTrend.map(\.amount), [2_000, 0, 102])
        XCTAssertEqual(summary.debtTrend.map(\.amount), [0, 498, 99])
        XCTAssertEqual(summary.trend.map(\.amount), [2_000, -498, 3])
        XCTAssertEqual(summary.balances[spare.id], 1_388)
        XCTAssertEqual(summary.debtComposition.map(\.id), ["cash"])
        XCTAssertEqual(summary.composition.map(\.id), ["credit"])
        XCTAssertEqual(summary.net, 3)
    }

    func testLargeBalancesPreserveCentsAboveDoublePrecision() {
        let large = LedgerAccount(name: "储蓄", kind: "bank", opening: Entry.maxAmount)
        let small = item(family, large, amount: 1, date: "2026-01-31")
        // 加上期初后共 9224 笔上限金额，多出的一分无法用 Double 精确表示。
        let records = (0..<9_223).map { _ in
            item(family, large, amount: Entry.maxAmount, date: "2026-01-31")
        } + [small]
        let total = AssetBalance.total(for: large, entries: records, movements: [])
        XCTAssertEqual(total, Decimal(9_224) * 999_999_999_999 + 1)
        let summary = AssetSummary(accounts: [large], entries: records, movements: [])
        XCTAssertEqual(summary.assetTrend.last?.amount, total)
        XCTAssertEqual(summary.trend.last?.amount, total)
    }
}
