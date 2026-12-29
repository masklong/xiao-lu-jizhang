import SwiftUI
import XCTest
@testable import FamilyLedger

@MainActor
final class MotionTests: XCTestCase {
    func testReduceMotionDisablesEveryCustomPace() {
        for pace in LedgerMotion.allCases {
            XCTAssertNil(pace.animation(reduceMotion: true))
            XCTAssertNotNil(pace.animation(reduceMotion: false))
        }
    }

    // 离场中的旧输入框可能晚于新框发出编辑通知。
    func testClosingSearchDisconnectsOldField() {
        var query = "旧条件"
        let search = EntrySearch(query: Binding(get: { query }, set: { query = $0 }),
                                 focused: .constant(true), composing: .constant(false))
        let coordinator = search.makeCoordinator()
        let field = UITextField()
        field.delegate = coordinator
        field.addTarget(coordinator, action: #selector(EntrySearch.Coordinator.changed), for: .editingChanged)
        field.text = "交通"
        field.sendActions(for: .editingChanged)
        XCTAssertEqual(query, "交通")

        EntrySearch.dismantleUIView(field, coordinator: coordinator)
        query = "新条件"
        field.text = ""
        field.sendActions(for: .editingChanged)
        XCTAssertNil(field.delegate)
        XCTAssertEqual(query, "新条件")
    }
}
