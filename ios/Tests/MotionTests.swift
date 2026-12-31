import SwiftUI
import XCTest
@testable import FamilyLedger

@MainActor
final class MotionTests: XCTestCase {
    func testAmountEditKeepsRawSeparatorsAndRepeatedDigits() {
        let end = NSRange(location: 2, length: 0)
        XCTAssertEqual(AmountEdit.resolve(text: "60", range: end, replacement: "0"), .append("0"))
        for separator in [".", ","] {
            XCTAssertEqual(AmountEdit.resolve(text: "60", range: end, replacement: separator), .append(separator))
            XCTAssertEqual(AmountEdit.resolve(text: "60" + separator + "50",
                                              range: NSRange(location: 4, length: 1), replacement: ""), .erase("0"))
        }
        XCTAssertEqual(AmountEdit.resolve(text: "0", range: NSRange(location: 0, length: 1),
                                          replacement: ""), .erase("0"))
    }

    func testAmountEditLeavesBulkAndMiddleChangesToKeyboard() {
        let middle = NSRange(location: 1, length: 0)
        let selection = NSRange(location: 1, length: 2)
        XCTAssertNil(AmountEdit.resolve(text: "600", range: middle, replacement: "0"))
        XCTAssertNil(AmountEdit.resolve(text: "600", range: selection, replacement: "1"))
        XCTAssertNil(AmountEdit.resolve(text: "600", range: selection, replacement: ""))
        XCTAssertNil(AmountEdit.resolve(text: "6", range: middle, replacement: "00.10"))
        XCTAssertNil(AmountEdit.resolve(text: "6", range: middle, replacement: "元"))
    }

    // 通过真实键盘响应链检查选区修改。保存立即结束时，上一帧排队的禁用不能锁住新草稿。
    func testAmountSelectionAndImmediateUnlock() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        var draft = ""
        let input = AnimatedAmountInput(text: Binding(get: { draft }, set: { draft = $0 }))
        let host = UIHostingController(rootView: input)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        func amountField(in view: UIView) -> AmountTextField? {
            if let field = view as? AmountTextField { return field }
            return view.subviews.compactMap { amountField(in: $0) }.first
        }

        let field = try XCTUnwrap(amountField(in: host.view))
        XCTAssertTrue(field.becomeFirstResponder())
        field.insertText("6")
        field.animates = false
        XCTAssertNotEqual(field.textColor, UIColor.clear)
        field.insertText("00.10")
        XCTAssertEqual(draft, "600.10")
        let first = try XCTUnwrap(field.position(from: field.beginningOfDocument, offset: 1))
        let third = try XCTUnwrap(field.position(from: first, offset: 2))
        field.selectedTextRange = field.textRange(from: first, to: third)
        field.insertText("8")
        XCTAssertEqual(draft, "68.10")

        field.setEditingAllowed(false)
        XCTAssertFalse(field.textField(field, shouldChangeCharactersIn: NSRange(location: 2, length: 0),
                                       replacementString: "9"))
        field.setEditingAllowed(true)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(field.isEnabled)
        field.deleteBackward()
        XCTAssertEqual(draft, "6.10")
    }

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

extension MotionTests {
    func testSelectionAndTodoSymbolContrast() throws {
        for mode in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: mode)
            func luminance(_ color: Color) -> Double {
                let resolved = UIColor(color).resolvedColor(with: traits)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a))
                XCTAssertEqual(a, 1)
                func linear(_ component: CGFloat) -> Double {
                    let value = Double(component)
                    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            }
            let foreground = luminance(LedgerStyle.onAccent)
            for fill in [LedgerStyle.signal, LedgerStyle.accent, LedgerStyle.mint, LedgerStyle.secondary] {
                let background = luminance(fill)
                let contrast = (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05)
                XCTAssertGreaterThanOrEqual(contrast, 3)
            }
        }
    }
}
