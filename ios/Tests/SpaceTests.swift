import XCTest
import UIKit
@testable import FamilyLedger

@MainActor
final class SpaceTests: XCTestCase {
    // 使用验收服务与内存钥匙串，避免访问手动调试或发行环境。
    func testLinkedJoinAndExcelImport() async throws {
        let bundle = Bundle.main
        let address = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "LedgerServer") as? String)
        try XCTSkipUnless(bundle.object(forInfoDictionaryKey: "LedgerTesting") as? String == "YES"
                          && address.hasPrefix("http://127.0.0.1:"), "需要 ios/test.sh 隔离服务")
        let host = Store(load: { nil }, save: { _ in })
        try await host.enter(address, "创建人", nil)
        let invite = try XCTUnwrap(host.session?.code)
        var saved: Session?
        let store = Store(load: { nil }, save: { saved = $0 })
        let username = String(UUID().uuidString.prefix(12))
        let password = UUID().uuidString
        try await store.login(address, username: username, password: password, register: true)
        try await store.syncWorkspace()
        try await store.changeCatalog(scope: "account", previous: "", path: "饭卡")
        try await store.changeCatalog(scope: "expense", previous: "", path: "餐饮 / 午餐")
        // 用合成的长图走实际缩略图、上传、增量、工作簿和家庭快照链路。
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 160))
        let data = renderer.pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
        }
        let photo = try await CatalogArtwork.photo(data)
        XCTAssertEqual(photo.image?.size, CGSize(width: 96, height: 96))
        let symbol = try CatalogArtwork("star.fill")
        try await store.changeCatalog(scope: "expense", previous: "餐饮 / 午餐", path: "餐饮 / 午餐", artwork: photo)
        try await store.changeCatalog(scope: "account", previous: "微信", path: "微信", artwork: symbol)
        let account = LedgerAccount(name: "校园卡", kind: "custom:饭卡", opening: 1000)
        try await store.write(account)
        let book = try XCTUnwrap(store.currentBook)
        let entry = Entry(id: UUID().uuidString, amount: 550, kind: "expense", category: "餐饮 / 午餐",
                          date: "2026-06-10", note: "", bookId: book.id, accountId: account.id)
        try await store.write(entry)
        XCTAssertEqual(store.workspace?.catalogIcons?["expense"]?["餐饮 / 午餐"], photo)
        let document = try LedgerExcel(data: await store.response("excel", "GET"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: file) }
        try document.data.write(to: file)
        let copy = try await LedgerExcel.read(file)
        XCTAssertEqual(copy.data, document.data)

        try await store.linkFamily(name: "访客", code: invite, requestID: UUID())
        XCTAssertNil(store.workspace)
        XCTAssertEqual(saved?.owner, false)
        try await store.syncWorkspace()
        XCTAssertTrue(store.entries.isEmpty)
        let preview = try await store.previewExcel(copy)
        XCTAssertEqual(preview.counts["entries"], 1)
        XCTAssertTrue(store.accounts.isEmpty)
        try await store.importExcel(copy, preview: preview)
        XCTAssertEqual(store.assetSummary.balances[account.id], 450)
        XCTAssertEqual(store.entries.first?.author, "访客")
        try await host.syncWorkspace()
        XCTAssertEqual(host.entries.first?.category, entry.category)
        XCTAssertEqual(host.workspace?.catalogIcons?["expense"]?["餐饮 / 午餐"], photo)
        XCTAssertEqual(host.accountIcon("wechat"), symbol)
        XCTAssertEqual(host.accountKinds.last, "custom:饭卡")
        try store.returnToPersonal()
        XCTAssertNil(store.snapshot)
        store.leave()
        try await store.login(address, username: username, password: password, register: false)
        try await store.syncWorkspace()
        XCTAssertEqual(store.entries.first?.author, username)
        try await store.loadFamily()
        let link = try XCTUnwrap(store.family?.links?.first)
        try store.switchFamily(link)
        try await store.syncWorkspace()
        XCTAssertEqual(store.entries.first?.author, "访客")
        try await host.loadFamily()
        try await host.removeMember(link.id)
        do {
            try await store.syncWorkspace()
            XCTFail("移除后不应继续访问家庭")
        } catch is Failure {
            XCTAssertEqual(saved?.personal, true)
            XCTAssertNil(store.snapshot)
        }
        try await store.syncWorkspace()
        XCTAssertEqual(store.entries.first?.author, username)
    }

    func testOnlyOriginalExpenseCanStayAtParent() throws {
        let book = LedgerBook(name: "日常", icon: "book")
        let old = Entry(id: UUID().uuidString, amount: 100, kind: "expense", category: "餐饮",
                        date: "2026-01-01", note: "", bookId: book.id)
        let space = LedgerWorkspace(books: [book], accounts: [], entries: [old], budgets: [], movements: [],
                                    catalog: [CatalogItem(scope: "expense", path: "餐饮 / 早餐")])
        let edit = EntryForm(EntryDraft(entry: old, date: Date(), bookId: book.id))
        XCTAssertNil(edit.categoryIssue(original: old, in: space))
        var copy = EntryForm(try XCTUnwrap(EntryDraft.repeating(old, in: book, accounts: [])))
        XCTAssertNotNil(copy.categoryIssue(original: nil, in: space))
        copy.category = "餐饮 / 其他"
        XCTAssertNotNil(copy.categoryIssue(original: nil, in: space))
        copy.category = "餐饮 / 早餐"
        XCTAssertNil(copy.categoryIssue(original: nil, in: space))
        copy.expense = false
        copy.category = "工资 / 绩效"
        XCTAssertNotNil(copy.categoryIssue(original: old, in: space))
    }

    func testRejectInvalidPhotos() async {
        do {
            _ = try await CatalogArtwork.photo(Data("无图片".utf8))
            XCTFail("无效图片必须拒绝")
        } catch is Failure {
        } catch {
            XCTFail("错误类型不符")
        }
    }
}

extension SpaceTests {
    func testFamilyActionsDistinguishMembersAndDescribeConsequences() {
        let labels = FamilyProfile.avatars.map { FamilyManagement.avatarName($0) }
        XCTAssertEqual(Set(labels).count, FamilyProfile.avatars.count)
        XCTAssertFalse(labels.contains("家庭头像"))
        let target = Member(id: UUID().uuidString, name: "小雨", owner: false, current: false)
        let send = FamilyManagement.OwnershipChange.transfer(target)
        let cancel = FamilyManagement.OwnershipChange.cancel(target)
        let accept = FamilyManagement.OwnershipChange.accept
        for action in [send, cancel] {
            XCTAssertTrue(action.title.contains(target.name))
            XCTAssertTrue(action.title.contains(String(target.id.suffix(6))))
        }
        XCTAssertEqual(Set([send.button, cancel.button, accept.button]).count, 3)
        XCTAssertTrue(send.consequence.contains("普通成员"))
        XCTAssertTrue(accept.consequence.contains("管理恢复码将失效"))
        XCTAssertTrue(cancel.consequence.contains("仍是家庭创建者"))
    }
}
