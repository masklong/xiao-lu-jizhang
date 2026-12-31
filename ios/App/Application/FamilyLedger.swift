import SwiftUI
import UserNotifications

@main
struct FamilyLedger: App {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    @AppStorage("ledger.appearance") private var appearance = "light"

    init() {
        UNUserNotificationCenter.current().delegate = TodoReminders.shared
    }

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
                    if store.hasSpace {
                        Book()
                            .id(store.visit.id)
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    } else {
                        Welcome()
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    }
                }
                .ledgerMotion(.feedback, value: store.hasSpace)
            }
            .onChange(of: store.lastSync) { _, date in
                if date != nil, let space = store.reminderSpace {
                    TodoReminders.shared.update(store.todos, space: space, visit: store.visit.id)
                }
            }
            .onChange(of: store.cloudSession, initial: true) { old, new in
                if new == nil, store.credentialReadIssue == nil {
                    TodoReminders.shared.update(nil, space: nil)
                } else if let id = old?.link?.id, new?.personal == true, new?.savedKeys?[id] == nil {
                    TodoReminders.shared.update(nil, space: new?.reminderSpace, removing: [id])
                }
            }
            .onChange(of: store.family?.links) { _, links in
                if let links, let session = store.session, let keys = session.savedKeys {
                    let removed = Set(keys.keys).subtracting(links.map(\.id))
                    if !removed.isEmpty {
                        TodoReminders.shared.update(nil, space: session.reminderSpace, removing: removed)
                    }
                }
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
