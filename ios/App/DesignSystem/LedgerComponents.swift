import SwiftUI

enum LedgerPreferences {
    // 界面测试用独立偏好键，重启同一测试时仍可核对记忆效果。
    static let amountPrivacyKey: String = {
        let key = "ledger.amountsHidden"
        #if DEBUG && targetEnvironment(simulator)
        if let raw = ProcessInfo.processInfo.environment["LEDGER_TEST_SESSION"], let id = UUID(uuidString: raw) {
            return key + "." + id.uuidString
        }
        #endif
        return key
    }()
}

// 通用面板承载正文，重点汇总单独上色。
extension View {
    func ledgerScene() -> some View {
        background(LedgerStyle.paper.ignoresSafeArea())
            .tint(LedgerStyle.accent)
    }

    func ledgerPanel(radius: CGFloat = 20) -> some View {
        background { LedgerPaper(radius: radius) }
    }

    func ledgerHero(_ tone: LedgerTone, raised: Bool = true) -> some View {
        background { LedgerPaper(tone: tone, radius: 26, raised: raised) }
    }

    func ledgerPrimaryButton() -> some View {
        buttonStyle(LedgerPrimaryStyle())
    }

    func ledgerSelection(_ selected: Bool, in namespace: Namespace.ID? = nil) -> some View {
        foregroundStyle(selected ? LedgerStyle.onAccent : LedgerStyle.secondary)
            .background {
                if selected, let namespace {
                    LedgerKey(shape: Capsule()).matchedGeometryEffect(id: "selection", in: namespace)
                        .allowsHitTesting(false)
                } else if selected {
                    LedgerKey(shape: Capsule())
                }
            }
    }
}

// 短选项共用同一块滑动底片。辅助字号下改成原生菜单，保留完整选项名。
struct LedgerSegments<Choice: Hashable>: View {
    let title: String
    let choices: [Choice]
    @Binding var selection: Choice
    let label: (Choice) -> String
    @Namespace private var highlight
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            Picker(title, selection: $selection) {
                ForEach(choices, id: \.self) { option in
                    Text(label(option)).tag(option)
                }
            }
            .pickerStyle(.menu)
        } else {
            HStack(spacing: 2) {
                ForEach(choices, id: \.self) { option in
                    Button { selection = option } label: {
                        Text(label(option)).font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .ledgerPress()
                    .ledgerSelection(selection == option, in: highlight)
                    .accessibilityAddTraits(selection == option ? .isSelected : [])
                }
            }
            .padding(3)
            .ledgerRail()
            .ledgerMotion(.selection, value: selection)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        }
    }
}

private struct LedgerPrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .foregroundStyle(enabled ? LedgerStyle.onAccent : LedgerStyle.secondary)
            .tint(enabled ? LedgerStyle.onAccent : LedgerStyle.secondary)
            .background {
                if enabled {
                    LedgerKey(shape: Capsule())
                } else {
                    Capsule().fill(LedgerStyle.well)
                }
            }
            .contentShape(Capsule())
            .ledgerMotion(.feedback, value: enabled)
            .ledgerPressed(configuration.isPressed)
    }
}

// 同一分组各行使用横向渐变，行高变化时仍能连续衔接。
struct LedgerRowBackground: View {
    var tone: LedgerTone?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LedgerStyle.surface.overlay {
            if let tone {
                LinearGradient(colors: [.clear, tone.face.opacity(scheme == .light ? 0.36 : 0.14)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
    }
}

// 空状态保留可行动的说明，按钮由所在业务提供。
struct LedgerEmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .ledgerSymbol(symbol)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 56, height: 56)
                .ledgerDisc(tone: LedgerTone.blue.face)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(LedgerStyle.ink).accessibilityAddTraits(.isHeader)
                .ledgerReplacement(title)
            Text(message).font(.subheadline).lineSpacing(3).foregroundStyle(LedgerStyle.secondary)
                .ledgerReplacement(message)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

// 下拉刷新失败时保留现有内容，弹层内也能就地重试。
struct SyncFailureNotice: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(spacing: 0) {
            if store.refreshFailed, let date = store.lastSync {
                HStack {
                    Text((store.isLocal ? "读取失败 · 上次读取 " : "更新失败 · 上次同步 ") + date.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("重试") { Task { await store.refresh() } }
                        .font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
                        .disabled(store.busy)
                        .accessibilityIdentifier("book.retry")
                }
                .padding(.horizontal, 14)
                .background { LedgerPaper(tone: .peach, radius: 18) }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
            }
        }
        .ledgerMotion(.feedback, value: store.refreshFailed)
    }
}

// 消息与本次保存绑定。即使连续两笔文字相同，也各自播报、独立计时。
struct LedgerReceipt: Identifiable {
    let id = UUID()
    let message: String
    var flight: EntryFlight?
}

struct LedgerConfirmation: View {
    @Binding var receipt: LedgerReceipt?
    let identifier: String
    var duration: Duration = .seconds(2)

    var body: some View {
        ZStack {
            if let receipt {
                Label(receipt.message, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LedgerStyle.onAccent)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background { LedgerKey(shape: Capsule()) }
                    .padding(.horizontal, 18).padding(.bottom, 10)
                    .accessibilityIdentifier(identifier)
                    .id(receipt.id)
                    .transition(.ledgerReveal)
            }
        }
        .allowsHitTesting(false)
        .ledgerMotion(.reveal, value: receipt?.id)
        .task(id: receipt?.id) {
            guard let current = receipt else { return }
            AccessibilityNotification.Announcement(current.message).post()
            do { try await Task.sleep(for: duration) } catch { return }
            if current.id == receipt?.id { receipt = nil }
        }
    }
}
