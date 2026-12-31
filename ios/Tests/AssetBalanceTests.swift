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

    func testTrendCarriesForwardEarlierChangesAndSkipsEmptyMonths() {
        let dates = ["2025-11", "2025-12", "2026-02", "2026-04", "2026-05", "2026-06", "2026-08"]
        let entries = dates.reversed().map { item(travel, cash, amount: -100, date: $0 + "-01") }
        let summary = AssetSummary(accounts: [cash], entries: entries, movements: [])
        XCTAssertEqual(summary.trend.map(\.id), Array(dates.dropFirst()))
        XCTAssertEqual(summary.trend.map(\.amount), [9_800, 9_700, 9_600, 9_500, 9_400, 9_300])
        XCTAssertEqual(summary.balances[cash.id], 9_300)
    }
}

extension AssetBalanceTests {
    func testRepaymentBindsTheDestinationBalanceAndInvalidatesStaleFullAmount() throws {
        let loan = LedgerAccount(name: "贷款", kind: "loan", opening: -4000)
        let fill = AssetBalance.DebtFill(accountID: card.id, amount: 4000)
        let id = UUID().uuidString
        func draft(_ target: LedgerAccount, balance: Decimal, filled: AssetBalance.DebtFill? = nil) -> LedgerMovement? {
            AssetBalance.transfer(id: id, source: cash.id, destination: target.id, amount: 4000,
                                  date: "2026-12-01", note: "", fill: filled, accounts: [cash, target],
                                  balances: [cash.id: 10000, target.id: balance])
        }
        let transfer = try XCTUnwrap(draft(card, balance: -4000, filled: fill))
        XCTAssertEqual(transfer.expectedBalance, -4000)
        XCTAssertNil(transfer.snapshotValue.expectedBalance)
        XCTAssertNil(draft(card, balance: -3999, filled: fill))
        XCTAssertNil(draft(card, balance: -4001, filled: fill))
        XCTAssertNil(draft(loan, balance: -4000, filled: fill))
        XCTAssertEqual(draft(card, balance: 0)?.expectedBalance, 0)
        XCTAssertEqual(draft(loan, balance: 30)?.expectedBalance, 30)
        XCTAssertNil(try XCTUnwrap(draft(spare, balance: 1000)).expectedBalance)
    }

    func testRemovedTransferAccountRequiresReselectionWithoutChangingDraft() throws {
        let id = UUID().uuidString
        func draft(_ source: LedgerAccount) -> LedgerMovement? {
            AssetBalance.transfer(id: id, source: source.id, destination: card.id, amount: 1234,
                                  date: "2026-12-01", note: "还款", fill: nil, accounts: [spare, card],
                                  balances: [spare.id: 2000, card.id: -4000])
        }
        XCTAssertNil(draft(cash))
        let changed = try XCTUnwrap(draft(spare))
        XCTAssertEqual(changed.id, id)
        XCTAssertEqual(changed.amount, 1234)
        XCTAssertEqual(changed.date, "2026-12-01")
        XCTAssertEqual(changed.note, "还款")
        XCTAssertEqual(changed.expectedBalance, -4000)
    }

    func testOnlyVisibleCurrentDebtCanFillRepaymentAmount() {
        func amount(_ account: LedgerAccount, _ balance: Decimal, hidden: Bool = false) -> Int? {
            AssetBalance.repaymentAmount(for: account, balances: [account.id: balance], hidden: hidden)
        }
        var loan = LedgerAccount(name: "贷款", kind: "loan", opening: -30_000)
        XCTAssertEqual(amount(card, -1234), 1234)
        XCTAssertEqual(amount(loan, -8000), 8000)
        XCTAssertNil(amount(cash, -8000))
        XCTAssertNil(amount(card, -1234, hidden: true))
        XCTAssertNil(amount(card, 0))
        XCTAssertNil(amount(loan, 20))
        XCTAssertNil(amount(loan, -Decimal(Entry.maxAmount) - 1))
        loan.archived = true
        XCTAssertNil(amount(loan, -8000))
        XCTAssertNil(AssetBalance.repaymentAmount(for: card, balances: [:], hidden: false))
    }

    func testRepaymentWarningsUseCurrentDebtAndRespectVisibility() {
        let balances = [card.id: Decimal(-8000), cash.id: Decimal(10000), spare.id: Decimal(-1000)]
        func warning(_ target: LedgerAccount, _ amount: Int, hidden: Bool = false) -> String? {
            AssetBalance.repaymentReview(for: transfer(cash, target, amount), accounts: [cash, card, spare],
                                         balances: balances, hidden: hidden)?.message
        }
        XCTAssertNil(warning(card, 7999))
        XCTAssertNil(warning(card, 8000))
        XCTAssertNil(warning(spare, 10000))
        let overpaid = warning(card, 10000)
        XCTAssertTrue(overpaid?.contains("20.00") == true)
        XCTAssertTrue(overpaid?.contains("不会计入支出") == true)
        XCTAssertFalse(warning(card, 10000, hidden: true)?.contains(where: \.isNumber) ?? true)
        let payment = transfer(cash, card, 10000)
        let before = AssetBalance.repaymentReview(for: payment, accounts: [card], balances: balances, hidden: true)
        let after = AssetBalance.repaymentReview(for: payment, accounts: [card], balances: [card.id: -9000], hidden: true)
        XCTAssertEqual(before?.message, after?.message)
        XCTAssertNotEqual(before, after)
    }

    func testExclusionAndUndoUseOppositeSignsAndHideAmounts() {
        XCTAssertTrue(AssetBalance.exclusionImpact(balance: -6000, hidden: false).contains("增加 ¥60.00"))
        XCTAssertTrue(AssetBalance.exclusionImpact(balance: 1000, hidden: false).contains("减少 ¥10.00"))
        XCTAssertFalse(AssetBalance.exclusionImpact(balance: -6000, hidden: true).contains(where: \.isNumber))
        let repayment = transfer(cash, card, 2000)
        let message = AssetBalance.undoMessage(for: repayment, accounts: [cash, card], hidden: false)
        XCTAssertTrue(message.contains("「现金」余额增加 ¥20.00"))
        XCTAssertTrue(message.contains("「信用卡」余额减少 ¥20.00"))
        let hidden = AssetBalance.undoMessage(for: repayment, accounts: [cash, card], hidden: true)
        XCTAssertEqual(hidden, "撤销后，「现金」余额增加，「信用卡」余额减少。收支不变。")
    }
}

// 通过受控响应核对保存失败、只读确认及并发调账，无真实钥匙串读写。
@MainActor
final class AssetMovementRecoveryTests: XCTestCase {
    private let home = LedgerBook(name: "家庭", icon: "house", primary: true, revision: 1)
    private let wallet = LedgerAccount(name: "钱包", kind: "cash", opening: 10000, revision: 1)
    private let card = LedgerAccount(name: "卡", kind: "credit", opening: -8000, revision: 1)

    private func makeStore(transport: @escaping SpaceClient.Transport) throws -> Store {
        let session = Session(base: try Session.apiBase("https://ledger.example.test"),
                              token: String(repeating: "t", count: 43), code: String(repeating: "A", count: 20))
        let store = Store(load: { session }, save: { _ in XCTFail() }, transport: transport)
        let data = LedgerWorkspace(books: [home], accounts: [wallet, card], entries: [], budgets: [], movements: [])
        try store.apply(WorkspaceSnapshot(data))
        return store
    }

    private func reply(_ request: URLRequest, movements: [LedgerMovement] = [], accounts: [LedgerAccount]? = nil,
                       status: Int = 200) throws -> (Data, URLResponse) {
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
                                                     httpVersion: nil, headerFields: ["Content-Type": "application/json"]))
        let workspace = LedgerWorkspace(books: [home], accounts: accounts ?? [wallet, card], entries: [], budgets: [], movements: movements)
        let data = try status == 200 ? JSONEncoder().encode(workspace) : JSONEncoder().encode(["error": "操作失败"])
        return (data, response)
    }

    func testAccountLostReplyAdoptsOnlyMatchingFieldsAndNewRevision() async throws {
        var edit = wallet
        edit.name = "家用"
        for changedElsewhere in [true, false] {
            var latest = edit
            latest.revision += 1
            if changedElsewhere { latest.included = false }
            var calls = [String]()
            let store = try makeStore { request in
                calls.append(try XCTUnwrap(request.httpMethod))
                if calls.count == 1 { throw URLError(.networkConnectionLost) }
                return try self.reply(request, accounts: [latest, self.card])
            }
            let confirmed = try await store.saveAccount(edit)
            XCTAssertEqual(confirmed, !changedElsewhere)
            XCTAssertEqual(store.accounts.first, latest)
            XCTAssertEqual(calls, ["PUT", "GET"])
        }
    }

    func testUndoLostReplyDoesNotDeleteOrReplaceSimilarMovement() async throws {
        let movement = LedgerMovement(kind: "transfer", accountId: wallet.id, toAccountId: card.id, amount: 500,
                                      date: "2026-12-01", note: "", revision: 1)
        var different = movement
        different.id = UUID().uuidString.lowercased()
        var calls = [String]()
        let store = try makeStore { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if calls.count == 1 { throw URLError(.timedOut) }
            return try self.reply(request, movements: [different])
        }
        let start = LedgerWorkspace(books: [home], accounts: [wallet, card], entries: [], budgets: [],
                                    movements: [movement, different])
        try store.apply(WorkspaceSnapshot(start))
        try await store.undoMovement(movement)
        XCTAssertEqual(calls, ["DELETE", "GET"])
        XCTAssertEqual(store.movements, [different])
        XCTAssertEqual(store.assetSummary.balances[wallet.id], 9500)
    }

    func testConflictReadsOnceAndRequiresFreshExplicitSave() async throws {
        let draft = LedgerMovement(kind: "adjustment", accountId: wallet.id, amount: 1000,
                                   date: "2026-12-01", note: "", expectedBalance: 10000)
        let other = LedgerMovement(kind: "transfer", accountId: wallet.id, toAccountId: card.id, amount: 1000,
                                   date: draft.date, note: "", revision: 1)
        var calls = [String]()
        let store = try makeStore { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            switch calls.count {
            case 1: return try self.reply(request, status: 409)
            case 2: return try self.reply(request, movements: [other])
            default:
                var update = try JSONDecoder().decode(LedgerMovement.self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(update.id, draft.id)
                XCTAssertEqual(update.expectedBalance, 9000)
                XCTAssertEqual(update.amount, 2000)
                update.revision = 1
                return try self.reply(request, movements: [update.snapshotValue, other])
            }
        }
        let result = try await store.recordMovement(draft)
        XCTAssertEqual(result, .missing)
        XCTAssertEqual(calls, ["POST", "GET"])
        let current = try XCTUnwrap(store.assetSummary.balances[wallet.id])
        XCTAssertEqual(current, 9000)
        let fresh = try XCTUnwrap(AssetBalance.adjustment(from: current, to: 11000))
        var approved = draft
        approved.expectedBalance = fresh.before
        approved.amount = fresh.amount
        let saved = try await store.recordMovement(approved)
        XCTAssertEqual(saved, .saved)
        XCTAssertEqual(calls, ["POST", "GET", "POST"])
        XCTAssertEqual(store.assetSummary.balances[wallet.id], 11000)
    }

    func testRepaymentConflictUsesOnlyTargetBalanceAndRequiresExplicitNewAmount() async throws {
        let original = LedgerMovement(kind: "transfer", accountId: wallet.id, toAccountId: card.id, amount: 8000,
                                      date: "2026-12-01", note: "全部还款", expectedBalance: -8000)
        // 只有转入端变化，钱包余额保持不变。
        let other = LedgerMovement(kind: "adjustment", accountId: card.id, amount: 500,
                                   date: original.date, note: "", revision: 1)
        var calls = [String]()
        let store = try makeStore { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            if calls.count == 2 { return try self.reply(request, movements: [other]) }
            var posted = try JSONDecoder().decode(LedgerMovement.self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(posted.id, original.id)
            if calls.count == 1 {
                XCTAssertEqual(posted.expectedBalance, -8000)
                return try self.reply(request, status: 409)
            }
            XCTAssertEqual(posted.expectedBalance, -7500)
            XCTAssertEqual(posted.amount, 7500)
            posted.revision = 1
            return try self.reply(request, movements: [posted.snapshotValue, other])
        }
        let result = try await store.recordMovement(original)
        XCTAssertEqual(result, .repaymentChanged)
        XCTAssertFalse(result.blocksEditing)
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertEqual(store.assetSummary.balances[wallet.id], 10000)
        let fresh = try XCTUnwrap(AssetBalance.transfer(id: original.id, source: wallet.id, destination: card.id,
                                                      amount: 7500, date: original.date, note: original.note,
                                                      fill: .init(accountID: card.id, amount: 7500),
                                                      accounts: store.accounts, balances: store.assetSummary.balances))
        let saved = try await store.recordMovement(fresh)
        XCTAssertEqual(saved, .saved)
        XCTAssertEqual(calls, ["POST", "GET", "POST"])
        XCTAssertEqual(store.assetSummary.balances[card.id], 0)
    }

    func testLostResultChecksIDAndFullContentsWithoutReplaying() async throws {
        let draft = LedgerMovement(kind: "adjustment", accountId: wallet.id, amount: 1000,
                                   date: "2026-12-01", note: "核对", expectedBalance: 10000)
        var confirmed = draft.snapshotValue
        confirmed.revision = 1
        var calls = [String]()
        let store = try makeStore { request in
            calls.append(try XCTUnwrap(request.httpMethod))
            switch calls.count {
            case 1: throw URLError(.timedOut)
            case 2, 3: return try self.reply(request, status: 503)
            default: return try self.reply(request, movements: [confirmed])
            }
        }
        let pending = try await store.recordMovement(draft)
        XCTAssertEqual(pending, .pending(draft))
        XCTAssertTrue(pending.blocksEditing)
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertTrue(store.refreshFailed)
        do {
            _ = try await store.verifyMovement(draft)
            XCTFail("手动回读失败也不能算作已确认")
        } catch let error as Failure {
            XCTAssertEqual(error.status, 503)
        }
        XCTAssertTrue(store.movements.isEmpty)
        let matched = try await store.verifyMovement(draft)
        XCTAssertEqual(matched, .saved)
        var different = draft
        different.note = "已修改"
        let mismatch = try await store.verifyMovement(different)
        XCTAssertEqual(mismatch, .collision)
        different.id = UUID().uuidString
        let missing = try await store.verifyMovement(different)
        XCTAssertEqual(missing, .missing)
        XCTAssertFalse(missing.blocksEditing)
        XCTAssertEqual(calls, ["POST", "GET", "GET", "GET", "GET", "GET"])
    }

    func testTransferLostReplyAutomaticallyVerifiesOriginalOnce() async throws {
        let draft = LedgerMovement(kind: "transfer", accountId: wallet.id, toAccountId: card.id, amount: 2000,
                                   date: "2026-12-01", note: "")
        for found in [true, false] {
            var calls = [String]()
            var saved = draft
            saved.revision = 1
            if !found { saved.id = UUID().uuidString }
            let store = try makeStore { request in
                calls.append(try XCTUnwrap(request.httpMethod))
                if calls.count == 1 { throw URLError(.networkConnectionLost) }
                return try self.reply(request, movements: [saved])
            }
            let result = try await store.recordMovement(draft)
            XCTAssertEqual(result, found ? .saved : .missing)
            XCTAssertEqual(calls, ["POST", "GET"])
            XCTAssertEqual(store.movements, [saved])
        }
    }

    func testTransferServiceFailureAndFailedConflictCheckHoldOriginalID() async throws {
        let draft = LedgerMovement(kind: "transfer", accountId: wallet.id, toAccountId: card.id, amount: 2000,
                                   date: "2026-12-01", note: "")
        for failure in [408, 503, 409] {
            var calls = [String]()
            let store = try makeStore { request in
                calls.append(try XCTUnwrap(request.httpMethod))
                if calls.count == 1 { return try self.reply(request, status: failure) }
                if calls.count == 2 { throw URLError(.timedOut) }
                return try self.reply(request)
            }
            let pending = try await store.recordMovement(draft)
            XCTAssertEqual(pending, .pending(draft))
            XCTAssertEqual(calls, ["POST", "GET"])
            let missing = try await store.verifyMovement(draft)
            XCTAssertEqual(missing, .missing)
            XCTAssertEqual(calls, ["POST", "GET", "GET"])
        }
    }
}
