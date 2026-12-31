import XCTest
@testable import FamilyLedger

final class WelcomeAndBookTests: XCTestCase {
    private let invite = String(repeating: "AB01", count: 5)
    private let server = "https://family.example.test/group/"

    // 用实际分享文案回填，覆盖单行输入框处理换行的几种方式。
    func testSharedInvitationRequiresMatchingOrApprovedServer() throws {
        let target = try Session.apiBase(server)
        let owner = Session(base: target, token: String(repeating: "x", count: 43),
                            code: invite, name: "家长", owner: true)
        let message = try XCTUnwrap(owner.invitationText)
        let other = "https://family.example.test/different/"
        for separator in ["\n", " ", "", "\r\n"] {
            let input = FamilyAccessInput(message.replacingOccurrences(of: "\n", with: separator), mode: .join)
            XCTAssertEqual(input.code, invite)
            XCTAssertNil(input.hint)
            XCTAssertEqual(input.destination(server, approved: nil), target.absoluteString)
            XCTAssertNil(input.destination(other, approved: nil))
            XCTAssertNil(input.destination(other, approved: try Session.apiBase(other)))
            XCTAssertEqual(input.destination(other, approved: target), target.absoluteString)
        }
        XCTAssertTrue(FamilyAccessInput(message, mode: .recover).code.isEmpty)
    }

    func testRejectsAmbiguousOrInvalidInvitationWithoutExposingSecrets() {
        for prefix in ["https://name@family.example.test", "https://family.example.test?value=1", "http://family.example.test"] {
            let text = "一起用小鹿记账\n家庭服务器 \(prefix)\n邀请码 \(invite)"
            let input = FamilyAccessInput(text, mode: .join)
            XCTAssertTrue(input.code.isEmpty)
            XCTAssertNil(input.invitedServer)
            XCTAssertFalse(input.hint?.contains(invite) ?? true)
        }
        for text in [invite + invite, invite + "Z", "ABC12"] {
            let input = FamilyAccessInput(text, mode: .join)
            XCTAssertTrue(input.code.isEmpty)
            XCTAssertFalse(input.hint?.contains(text) ?? true)
        }
    }

    func testOnlyJoinAndRecoveryUseCodes() {
        let grouped = "ab01-ab01 ab01\nab01 ab01"
        XCTAssertEqual(FamilyAccessInput(grouped, mode: .join).code, invite)
        XCTAssertEqual(FamilyAccessInput(grouped, mode: .recover).hint, "恢复码还差 12 位")
        XCTAssertTrue(FamilyAccessInput(grouped, mode: .create).code.isEmpty)
        XCTAssertTrue(FamilyAccessInput(grouped, mode: .personal).code.isEmpty)
        let recovery = String(repeating: "ab01", count: 8)
        XCTAssertEqual(FamilyAccessInput(recovery, mode: .recover).code, recovery.uppercased())
        XCTAssertTrue(FamilyAccessInput(recovery, mode: .join).code.isEmpty)
    }

    func testCoverNamesAvoidArchivedDuplicatesAndPreserveTypedNames() {
        let books = [LedgerBook(name: "旅行账本", icon: "airplane", archived: true, revision: 1),
                     LedgerBook(name: "旅行账本 2", icon: "airplane", revision: 1)]
        var draft = BookDraft(LedgerBook(name: "", icon: "book.closed.fill"))
        draft.chooseCover("airplane", title: "旅行", books: books)
        XCTAssertEqual(draft.name, "旅行账本 3")
        draft.chooseCover("house.fill", title: "家庭", books: books)
        XCTAssertEqual(draft.name, "家庭账本")
        draft.rename("日常账本")
        draft.chooseCover("pawprint.fill", title: "宠物", books: books)
        XCTAssertEqual(draft.name, "日常账本")
        draft.rename("")
        draft.chooseCover("pawprint.fill", title: "宠物", books: books)
        XCTAssertEqual(draft.name, "宠物账本")
    }

    func testEditingCoverPreservesIdentityAndRestoresDraft() {
        let book = LedgerBook(name: "旅行账本", icon: "airplane", archived: true, revision: 5)
        var draft = BookDraft(book)
        draft.rename(" 旅行账本 ")
        XCTAssertFalse(draft.changed)
        draft.chooseCover("house.fill", title: "家庭", books: [book])
        XCTAssertTrue(draft.changed)
        var expected = book
        expected.icon = "house.fill"
        XCTAssertEqual(draft.value, expected)
        draft = BookDraft(draft.original)
        XCTAssertEqual(draft.value, book)
        XCTAssertFalse(draft.changed)
    }
}
