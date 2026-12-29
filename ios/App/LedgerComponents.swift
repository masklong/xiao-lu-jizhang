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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .foregroundStyle(enabled ? LedgerStyle.onAccent : LedgerStyle.secondary)
            .background(enabled ? LedgerStyle.accent : LedgerStyle.sky,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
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
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 56, height: 56)
                .background(LedgerStyle.sky, in: Circle())
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(LedgerStyle.ink).accessibilityAddTraits(.isHeader)
            Text(message).font(.subheadline).lineSpacing(3).foregroundStyle(LedgerStyle.secondary)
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
}
