import SwiftUI

// 只识别末尾的单次按键。选区、粘贴和整笔回填由系统直接显示，金额仍由 LedgerMoney 校验。
enum AmountEdit: Equatable {
    case append(String)
    case erase(String)

    private static let maxLength = LedgerMoney.input(Entry.maxAmount).utf8.count

    static func resolve(text: String, range: NSRange, replacement: String) -> Self? {
        guard text.utf8.count <= maxLength, text.utf8.allSatisfy(isAmountCharacter),
              range.location <= text.utf8.count, range.length == text.utf8.count - range.location else { return nil }
        if range.length == 0, replacement.utf8.count == 1, replacement.utf8.allSatisfy(isAmountCharacter) {
            return .append(replacement)
        }
        if range.length == 1, replacement.isEmpty, let last = text.last {
            return .erase(String(last))
        }
        return nil
    }

    private static func isAmountCharacter(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || byte == 46 || byte == 44
    }
}

struct AnimatedAmountInput: UIViewRepresentable {
    enum Style {
        case main, balance, split

        func font(in traits: UITraitCollection) -> UIFont {
            let style: UIFont.TextStyle
            let weight: UIFont.Weight
            switch self {
            case .main: style = .largeTitle; weight = .bold
            case .balance: style = .title2; weight = .semibold
            case .split: style = .body; weight = .regular
            }
            let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
            let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            guard self != .split, let rounded = font.fontDescriptor.withDesign(.rounded) else { return font }
            return UIFont(descriptor: rounded, size: size)
        }
    }

    @Binding var text: String
    var style: Style = .main
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> AmountTextField {
        let field = AmountTextField()
        field.placeholder = AmountTextField.hint
        field.textColor = field.ink
        field.keyboardType = .decimalPad
        field.adjustsFontSizeToFitWidth = true
        field.textAlignment = style == .split ? .right : .left
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = field
        field.addTarget(field, action: #selector(AmountTextField.edited), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: AmountTextField, context: Context) {
        field.onEdit = { [binding = $text] value in binding.wrappedValue = value }
        let font = style.font(in: field.traitCollection)
        field.animates = enabled && !reduced && !typeSize.isAccessibilitySize
        if field.font != font {
            field.finishTransition()
            field.font = font
            field.minimumFontSize = font.pointSize * 0.55
            field.invalidateIntrinsicContentSize()
        }
        if field.markedTextRange == nil, field.text != text {
            field.finishTransition()
            field.text = text
        }
        field.setEditingAllowed(enabled)
    }

    static func dismantleUIView(_ field: AmountTextField, coordinator: ()) {
        field.onEdit = nil
        field.delegate = nil
        field.finishTransition()
    }
}

// UIKit 持有选区和键盘，装饰只在按键到落位之间存在。旧动画不能回写输入或接管下一次焦点。
final class AmountTextField: UITextField, UITextFieldDelegate {
    fileprivate static let hint = "0.00"
    fileprivate let ink = UIColor(LedgerStyle.ink)
    var onEdit: ((String) -> Void)?
    var animates = true {
        didSet { if !animates { finishTransition() } }
    }
    private var edit: AmountEdit?
    private var pasting = false
    private var transition: UIView?
    private var editingAllowed = true

    // 禁用正在编辑的 UITextField 会同步让出焦点，不能在 SwiftUI 更新视图时重入焦点布局。
    func setEditingAllowed(_ allowed: Bool) {
        guard editingAllowed != allowed else { return }
        editingAllowed = allowed
        if allowed || !isFirstResponder {
            isEnabled = allowed
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.editingAllowed else { return }
                self.isEnabled = false
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        finishTransition()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let transition, transition.bounds.size != bounds.size { finishTransition() }
    }

    override func paste(_ sender: Any?) {
        pasting = true
        defer { pasting = false }
        super.paste(sender)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        finishTransition()
    }

    func textFieldDidChangeSelection(_ textField: UITextField) {
        if !caretAtEnd { finishTransition() }
    }

    private var caretAtEnd: Bool {
        guard let selection = selectedTextRange, selection.isEmpty else { return false }
        return compare(selection.end, to: endOfDocument) == .orderedSame
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                   replacementString string: String) -> Bool {
        edit = nil
        guard editingAllowed else { return false }
        if animates, !pasting, markedTextRange == nil, caretAtEnd {
            edit = AmountEdit.resolve(text: text ?? "", range: range, replacement: string)
        }
        return true
    }

    @objc func edited() {
        let change = edit
        edit = nil
        finishTransition()
        guard markedTextRange == nil else { return }
        let value = text ?? ""
        onEdit?(value)
        guard animates, let change, caretAtEnd, isFirstResponder, let font else { return }
        animate(change, value: value, font: font)
    }

    func finishTransition() {
        guard transition != nil else { return }
        transition?.removeFromSuperview()
        transition = nil
        textColor = ink
        if placeholder == nil { placeholder = Self.hint }
    }

    private func animate(_ change: AmountEdit, value: String, font: UIFont) {
        let entering: Bool
        let digit: String
        switch change {
        case .append(let added): entering = true; digit = added
        case .erase(let removed): entering = false; digit = removed
        }
        let prefix = entering ? String(value.dropLast()) : value
        let row = UIView(frame: bounds)
        row.clipsToBounds = true
        row.isUserInteractionEnabled = false
        row.accessibilityElementsHidden = true

        func label(_ string: String) -> UILabel {
            let label = UILabel()
            label.font = font
            label.text = string
            label.textColor = ink
            label.sizeToFit()
            label.center.y = row.bounds.midY
            row.addSubview(label)
            return label
        }

        let fixed = label(prefix)
        let moving = label(digit)
        let width = fixed.bounds.width + moving.bounds.width
        // 缩字或横向滚动时只保留原生文字与光标。
        guard width + 4 <= bounds.width else { return }
        let trailing = textAlignment == .right
        fixed.frame.origin.x = trailing ? bounds.width - width - 2 : 0
        moving.frame.origin.x = fixed.frame.maxX
        let shift = trailing ? moving.bounds.width : 0
        let distance = min(12, font.pointSize * 0.35) * (digit == "." || digit == "," ? 0.32 : 1)
        let small = CGAffineTransform(translationX: shift, y: distance).scaledBy(x: 0.72, y: 0.72)
        let slide = CGAffineTransform(translationX: shift, y: 0)

        transition = row
        textColor = .clear
        if value.isEmpty { placeholder = nil }
        addSubview(row)
        if entering {
            fixed.transform = slide
            moving.transform = small
            moving.alpha = 0
        }
        // 退到空串时，原位恢复占位提示，草稿保留为空。
        if prefix.isEmpty {
            let hint = label(Self.hint)
            hint.textColor = .placeholderText
            if trailing { hint.frame.origin.x = bounds.width - hint.bounds.width }
            let up = CGAffineTransform(translationX: 0, y: -distance)
            hint.transform = entering ? .identity : up
            hint.alpha = entering ? 1 : 0
            UIView.animate(withDuration: 0.13) {
                hint.transform = entering ? up : .identity
                hint.alpha = entering ? 0 : 1
            }
        }
        UIView.animate(withDuration: entering ? 0.11 : 0.13, delay: 0, options: .curveEaseOut) {
            moving.alpha = entering ? 1 : 0
        }
        UIView.animate(withDuration: entering ? 0.22 : 0.15, delay: 0, options: .curveEaseOut) {
            fixed.transform = entering ? .identity : slide
            moving.transform = entering ? .identity : small
        } completion: { [weak self, weak row] _ in
            guard let self, let row, self.transition === row else { return }
            self.finishTransition()
        }
    }
}
