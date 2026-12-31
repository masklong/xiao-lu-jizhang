import SwiftUI

// 账户类型、分类与设备偏好在各空间使用相同的入口；云端管理和本机备份分开呈现。
struct CatalogLinks: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        if store.allows(.assets) {
            NavigationLink {
                CatalogManager(accounts: true)
            } label: {
                Label("账户类型管理", systemImage: "wallet.pass")
            }
            .accessibilityIdentifier("settings.accounts")
        }
        NavigationLink {
            CatalogManager(accounts: false)
        } label: {
            Label("收支分类管理", systemImage: "square.grid.2x2")
        }
        .accessibilityIdentifier("settings.categories")
    }
}

struct DevicePreferences: View {
    @AppStorage("ledger.appearance") private var appearance = "light"
    @AppStorage(LedgerPreferences.amountPrivacyKey) private var amountsHidden = false

    var body: some View {
        Group {
            Picker(selection: $appearance) {
                Text("浅色").tag("light")
                Text("深色").tag("dark")
                Text("跟随系统").tag("system")
            } label: {
                Label("外观", systemImage: "circle.lefthalf.filled")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("family.appearance")
            Toggle(isOn: $amountsHidden) {
                Label("隐藏明细金额", systemImage: "eye.slash")
            }
            .accessibilityIdentifier("family.hideAmounts")
            if amountsHidden {
                Text("隐藏首页、账本切换卡及流水明细中的金额。编辑器、图表和预算概览仍显示金额。资产页可单独隐藏。")
                    .font(.footnote).lineSpacing(3).foregroundStyle(LedgerStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.ledgerReveal)
            }
        }
        .ledgerMotion(value: amountsHidden)
    }
}

struct LocalSettings: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var privacy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("数据仅保存在本机", systemImage: "iphone")
                        .font(.headline)
                    Button(store.cloudSession == nil ? "登录或注册 · 加入家庭" : "返回云端账本",
                           systemImage: "person.crop.circle") {
                        store.useCloud()
                    }
                    .accessibilityIdentifier("space.cloud")
                } footer: {
                    Text("切换不会上传账目。如需复制，请进入目标云端空间，在设置中选择「复制本机账本到此空间」。卸载前请先备份。")
                }
                .listRowBackground(LedgerRowBackground(tone: .blue))
                if store.hasLoadedEntries {
                    Section("记账设置") { CatalogLinks() }
                        .listRowBackground(LedgerRowBackground())
                }
                Section("备份与恢复") {
                    if store.hasLoadedEntries {
                        NavigationLink {
                            LocalBackupView(restoring: false)
                        } label: { Label("导出加密备份", systemImage: "lock.doc") }
                        .accessibilityIdentifier("local.export")
                    }
                    NavigationLink {
                        LocalBackupView(restoring: true)
                    } label: { Label("从备份恢复", systemImage: "arrow.counterclockwise") }
                    .accessibilityIdentifier("local.restore")
                }
                .listRowBackground(LedgerRowBackground())
                Section("这台设备") {
                    DevicePreferences()
                    Button("隐私与数据说明", systemImage: "hand.raised") { privacy = true }
                }
                .listRowBackground(LedgerRowBackground())
            }
            .disabled(store.busy)
            .listSectionSpacing(16)
            .scrollContentBackground(.hidden)
            .ledgerScene()
            .navigationTitle("本机设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(store.busy).accessibilityIdentifier("family.done")
                }
            }
            .sheet(isPresented: $privacy) { PrivacyView().ledgerSheet() }
        }
        .interactiveDismissDisabled(store.busy)
        .reportErrors(store)
    }
}
