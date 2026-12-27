import SwiftUI

private enum AccessMode: String, CaseIterable {
    case create = "创建家庭"
    case join = "加入家庭"
    case recover = "换机恢复"

    var action: String {
        switch self {
        case .create: return "开启家庭账本"
        case .join: return "加入家庭账本"
        case .recover: return "恢复管理权限"
        }
    }
}

struct Welcome: View {
    @EnvironmentObject private var store: Store
    @State private var mode = AccessMode.create
    @State private var address = Self.initialServer

    // 在 Xcode 直接运行测试时，不允许 UI 测试写入日常调试库。
    private static var initialServer: String {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["LEDGER_TEST_SESSION"] != nil,
           Bundle.main.object(forInfoDictionaryKey: "LedgerTesting") as? String != "YES" {
            return ""
        }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "LedgerServer") as? String ?? ""
    }
    @State private var name = ""
    @State private var accessCode = ""
    @State private var privacy = false

    private var ready: Bool {
        guard !address.trimmed.isEmpty else { return false }
        switch mode {
        case .create: return name.trimmed.validName
        case .join: return name.trimmed.validName && !accessCode.trimmed.isEmpty
        case .recover: return !accessCode.trimmed.isEmpty
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                VStack(spacing: 18) {
                    Picker("使用方式", selection: $mode) {
                        ForEach(AccessMode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: mode) { _, _ in accessCode = "" }
                    fields
                    Button(action: submit) {
                        Group {
                            if store.busy { ProgressView() }
                            else { Text(mode.action).font(.headline) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(LedgerStyle.forest)
                        .background(LedgerStyle.honey, in: Capsule())
                    }
                    .opacity(ready ? 1 : 0.58)
                    .disabled(!ready)
                    .accessibilityIdentifier("welcome.submit")
                }
                .padding(18)
                .background(LedgerStyle.surface, in: RoundedRectangle(cornerRadius: 26))
                Button("隐私与数据说明") { privacy = true }
                    .font(.footnote)
                    .accessibilityIdentifier("welcome.privacy")
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 18)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .disabled(store.busy)
        }
        .background(LedgerStyle.paper)
        .scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $privacy) { PrivacyView() }
    }

    private var header: some View {
        VStack(spacing: 10) {
            if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
               let file = (primary["CFBundleIconFiles"] as? [String])?.last,
               let icon = UIImage(named: file) {
                Image(uiImage: icon).resizable()
                    .frame(width: 86, height: 86)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
            }
            Text("小鹿记账").font(.largeTitle.bold()).foregroundStyle(LedgerStyle.ink)
            Text("一家人的收支，一起记。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var fields: some View {
        if mode != .recover {
            field("你的昵称", icon: "person") {
                TextField("家人看到的名字", text: $name)
                    .textContentType(.nickname)
                    .accessibilityIdentifier("welcome.name")
            }
            if name.trimmed.unicodeScalars.count > 32 {
                Text("昵称最多 32 个字符").font(.footnote).foregroundStyle(.red)
            }
        }
        // 这些是服务端访问码，不应让系统把昵称和邀请码识别成账号密码对。
        switch mode {
        case .create:
            field("建家密钥", icon: "key") {
                SecureField("由服务器管理员提供（如有）", text: $accessCode)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("welcome.key")
            }
        case .join:
            field("家庭邀请码", icon: "envelope") {
                SecureField("家人发来的 20 位邀请码", text: $accessCode)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("welcome.invite")
            }
        case .recover:
            field("管理恢复码", icon: "lock.rotation") {
                SecureField("创建者保存的 32 位恢复码", text: $accessCode)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("welcome.recovery")
            }
            Text("仅供创建者换机使用。恢复后旧设备会退出，邀请码会更新。其他成员用新邀请码加入即可。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        field("家庭服务器", icon: "network") {
            TextField("请输入 HTTPS 地址", text: $address)
                .keyboardType(.URL)
                .accessibilityIdentifier("welcome.server")
        }
    }

    private func field<Content: View>(_ label: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(label, systemImage: icon).font(.subheadline.weight(.medium))
                .foregroundStyle(LedgerStyle.ink)
            content()
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 13)
                .frame(minHeight: 47)
                .background(LedgerStyle.paper, in: RoundedRectangle(cornerRadius: 13))
        }
    }

    private func submit() {
        guard ready else { return }
        Task {
            await store.run {
                // 提交时从输入控件移除访问码，避免系统把临时邀请码保存为登录密码。
                let submitted = accessCode
                accessCode = ""
                do {
                    switch mode {
                    case .create:
                        try await store.enter(address, name, nil, createKey: submitted)
                    case .join:
                        try await store.enter(address, name, submitted)
                    case .recover:
                        try await store.recover(address, submitted)
                    }
                } catch {
                    accessCode = submitted
                    throw error
                }
            }
        }
    }
}

struct PrivacyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("谁能看到账目") {
                    Text("昵称、账本、收支、预算和手动录入的账户余额都保存在你填写的服务器上。所有家庭成员均可管理这些数据。请只连接可信服务器，备注中不要填写密码、卡号等敏感信息。")
                }
                Section("设备与邀请") {
                    Text("登录凭据保存在此设备的钥匙串里。只有创建者可在家庭页分享邀请码、移除成员和更新恢复码。恢复码相当于管理权限，请单独保管。")
                }
                Section("退出与删除") {
                    Text("退出设备只清除本机登录。成员注销后无法再访问，已记流水会保留并隐藏原昵称，备注仍保留。创建者须先移除其他成员，注销后整个账本将从在线数据库删除。")
                    Text("历史备份由家庭服务器管理员管理，如需清理备份或处理数据问题，请联系提供服务器地址的家人。")
                }
                Section("数据用途") {
                    Text("应用仅向指定服务器发送记账、预算、资产和家庭管理所需数据，不接入广告或第三方统计，不读取银行卡、通讯录或位置。")
                }
            }
            .navigationTitle("隐私与数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}
