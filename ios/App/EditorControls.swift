import SwiftUI

extension View {
    func editorActions(_ prefix: String, busy: Bool, dismiss: DismissAction,
                       canSave: Bool, changed: Bool = false, unconfirmed: Bool = false,
                       offersSave: Bool = true, save: @escaping () -> Void) -> some View {
        modifier(EditorActions(prefix: prefix, busy: busy, dismiss: dismiss, canSave: canSave,
                               changed: changed, unconfirmed: unconfirmed, offersSave: offersSave, save: save))
    }
}

// 写入中锁定操作，明确放弃才清空有改动的草稿。
private struct EditorActions: ViewModifier {
    @EnvironmentObject private var store: Store
    let prefix: String
    let busy: Bool
    let dismiss: DismissAction
    let canSave: Bool
    let changed: Bool
    let unconfirmed: Bool
    let offersSave: Bool
    let save: () -> Void
    @State private var confirming = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                if offersSave {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            if changed || unconfirmed { confirming = true }
                            else { dismiss() }
                        }
                        .accessibilityIdentifier(prefix + ".cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        let waiting = store.saving && store.slowOperation
                        Button(action: save) {
                            ZStack {
                                Text("保存").fontWeight(.semibold).opacity(waiting ? 0 : 1)
                                if waiting { ProgressView().controlSize(.small) }
                            }
                        }
                        .accessibilityLabel(waiting ? "正在保存" : "保存")
                        .disabled(busy || !canSave)
                        .accessibilityIdentifier(prefix + ".save")
                    }
                }
            }
            .alert(unconfirmed ? "操作可能已生效，仍要关闭？" : "放弃未保存的修改？", isPresented: $confirming) {
                Button(unconfirmed ? "返回核对" : "继续编辑", role: .cancel) {}
                Button(unconfirmed ? "仍然关闭" : "放弃修改", role: .destructive) {
                    if unconfirmed { store.bookNotice = "上次操作结果未确认，请先刷新核对，避免重复记录。" }
                    dismiss()
                }
            } message: {
                if unconfirmed { Text("关闭不会撤销这次操作。建议先核对账本，避免重复记录。") }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy || changed || unconfirmed)
    }
}

extension Store {
    // 只有服务端确认成功才退出编辑页，失败时保留草稿和原请求标识。
    func submitEditor(dismiss: DismissAction, _ action: @escaping @MainActor () async throws -> Void) {
        Task {
            await runSaving {
                try await action()
                dismiss()
            }
        }
    }
}

enum EditorField {
    case amount, note
}

enum AmountEditor {
    case entry, budget
}

struct HideKeyboardButton: View {
    let focus: FocusState<EditorField?>.Binding

    var body: some View {
        Button {
            focus.wrappedValue = nil
        } label: {
            Label("收起键盘", systemImage: "keyboard.chevron.compact.down")
                .labelStyle(.iconOnly)
                .font(.body)
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(LedgerStyle.sky, in: Circle())
    }
}

// 货币单位与输入值分开，复制或重输时不引入货币符号。
struct EditorAmountField: View {
    let editor: AmountEditor
    @Binding var text: String
    let focus: FocusState<EditorField?>.Binding

    var body: some View {
        HStack(spacing: 10) {
            Text("¥").font(.title.bold()).foregroundStyle(LedgerStyle.accent).accessibilityHidden(true)
            TextField("0.00", text: $text)
                .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                .foregroundStyle(LedgerStyle.ink)
                .keyboardType(.decimalPad)
                .focused(focus, equals: .amount)
                .minimumScaleFactor(0.55)
                .accessibilityLabel(editor == .entry ? "金额（元）" : "预算金额（元）")
                .accessibilityIdentifier(editor == .entry ? "editor.amount" : "budget.amount")
            if focus.wrappedValue == .amount { HideKeyboardButton(focus: focus) }
        }
        .frame(minHeight: 52)
    }
}

struct EditorCategoryGrid: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let editor: AmountEditor
    let choices: [String]
    @Binding var selection: String

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 4)
        let prefix = editor == .entry ? "category." : "budget.choice."
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(choices, id: \.self) { name in
                let selected = selection == name
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { selection = name }
                } label: {
                    VStack(spacing: 6) {
                        CategoryIcon(category: name, selected: selected)
                            .overlay(alignment: .bottomTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, LedgerStyle.action)
                                        .background(.white, in: Circle())
                                        .offset(x: 2, y: 1)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                        Text(name)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LedgerStyle.accent : LedgerStyle.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(prefix + name)
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}
