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

// 内容面与控件仅依靠纯色层级区分。系统弹层保留原生手势与安全区。
extension View {
    func ledgerScene() -> some View {
        background(LedgerStyle.paper.ignoresSafeArea())
    }

    func ledgerPanel(radius: CGFloat = 20) -> some View {
        background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    func ledgerHero() -> some View {
        ledgerPanel(radius: 24)
    }

    func ledgerPrimaryButton() -> some View {
        buttonStyle(LedgerPrimaryStyle())
    }

    func ledgerSelection(_ selected: Bool, in namespace: Namespace.ID? = nil) -> some View {
        foregroundStyle(selected ? LedgerStyle.onAccent : LedgerStyle.secondary)
            .background {
                if selected, let namespace {
                    Capsule().fill(LedgerStyle.accent).matchedGeometryEffect(id: "selection", in: namespace)
                } else if selected {
                    Capsule().fill(LedgerStyle.accent)
                }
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
            .background(enabled ? LedgerStyle.accent : LedgerStyle.sky,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .ledgerMotion(.feedback, value: enabled)
            .ledgerPressed(configuration.isPressed)
    }
}

struct LedgerRowBackground: View {
    var body: some View { LedgerStyle.surface }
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
                .background(LedgerStyle.sky, in: Circle())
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
                    Text("更新失败 · 上次同步 " + date.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("重试") { Task { await store.refresh() } }
                        .font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
                        .disabled(store.busy)
                        .accessibilityIdentifier("book.retry")
                }
                .padding(.horizontal, 18)
                .background(LedgerStyle.paper)
            }
        }
        .ledgerMotion(.feedback, value: store.refreshFailed)
    }
}

// 消息与本次保存绑定。即使连续两笔文字相同，也各自播报、独立计时。
struct LedgerReceipt: Identifiable {
    let id = UUID()
    let message: String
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
                    .background(LedgerStyle.accent, in: RoundedRectangle(cornerRadius: 20))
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
