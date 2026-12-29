import SwiftUI

@main
struct FamilyLedger: App {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    @AppStorage("ledger.appearance") private var appearance = "light"

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "dark": return .dark
        case "system": return nil
        default: return .light
        }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                // 切换身份立即撤下旧内容，后台隐私遮罩始终在动画范围之外。
                ZStack {
                    if let session = store.session {
                        Book(session: session)
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    } else {
                        Welcome()
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    }
                }
                .ledgerMotion(.feedback, value: store.session != nil)
            }
            .reportErrors(store)
            .environmentObject(store)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .tint(LedgerStyle.accent)
            .preferredColorScheme(colorScheme)
            .privacySensitive()
            .overlay {
                if phase == .background {
                    LedgerStyle.paper.ignoresSafeArea()
                }
            }
        }
    }
}

extension View {
    @MainActor
    func reportErrors(_ store: Store) -> some View {
        alert("操作未完成", isPresented: Binding(
            get: { store.error != nil },
            set: { if !$0 { store.error = nil } }
        )) {
            Button("好") { store.error = nil }
        } message: {
            Text(store.error ?? "")
        }
    }
}
