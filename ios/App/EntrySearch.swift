import SwiftUI

// 只提交已经结束组词的文字。拼音候选期间不刷新筛选结果，也不触发读屏播报。
struct EntrySearch: UIViewRepresentable {
    @Binding var query: String
    @Binding var focused: Bool
    @Binding var composing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "分类、备注、记账人、账户或金额"
        field.accessibilityIdentifier = "book.query"
        field.accessibilityLabel = "搜索明细"
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.returnKeyType = .search
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        DispatchQueue.main.async { [weak field] in
            if field?.window != nil { field?.becomeFirstResponder() }
        }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        if field.markedTextRange == nil, field.text != query { field.text = query }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        let model: EntrySearch

        init(_ model: EntrySearch) { self.model = model }

        @objc func changed(_ field: UITextField) {
            model.composing = field.markedTextRange != nil
            if !model.composing { model.query = field.text ?? "" }
        }

        func textFieldDidBeginEditing(_ field: UITextField) { model.focused = true }
        func textFieldDidEndEditing(_ field: UITextField) { model.focused = false }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return true
        }
    }
}

struct SearchResultAnnouncement: Equatable {
    let book: String
    let month: String
    let scope: EntryScope
    let count: Int
    let term: String
    let composing: Bool

    var text: String { "\(book)，\(month)，\(scope.rawValue)，\(count) 笔" }
}
