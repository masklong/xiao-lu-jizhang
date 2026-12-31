import SwiftUI

// 设备撤销与修改凭据只从个人空间进入，不向家庭披露账号或设备列表。
struct AccountSecurity: View {
    @EnvironmentObject private var store: Store
    @State private var devices: [SignedInDevice] = []
    @State private var target: SignedInDevice?

    var body: some View {
        List {
            Section("已登录设备") {
                ForEach(devices) { device in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(device.device, systemImage: "iphone")
                            .font(.headline)
                        Text("登录于 " + date(device.created) + "，有效至 " + date(device.expires))
                            .font(.footnote).foregroundStyle(.secondary)
                        if device.current {
                            Text("当前设备").font(.subheadline).foregroundStyle(LedgerStyle.teal)
                        } else {
                            Button("退出这台设备", role: .destructive) { target = device }
                                .accessibilityIdentifier("device.revoke")
                        }
                    }
                    .padding(.vertical, 4)
                }
                if devices.isEmpty {
                    Button("重新读取设备") { Task { await reload() } }
                }
            }
            .listRowBackground(LedgerRowBackground(tone: .blue))
            Section {
                NavigationLink("修改密码") { SecretEditor(mode: .password) }
                NavigationLink("生成个人恢复密钥") { SecretEditor(mode: .key) }
            } footer: {
                Text("个人恢复密钥只能使用一次。请单独保存，切勿与家庭成员分享。")
            }
            .listRowBackground(LedgerRowBackground())
        }
        .disabled(store.busy)
        .scrollContentBackground(.hidden).ledgerScene()
        .navigationTitle("账号与设备")
        .task {
            await Task.yield()
            if !Task.isCancelled { await reload() }
        }
        .refreshable { await reload() }
        .confirmationDialog("这台设备访问个人和关联家庭的权限将同时失效。", isPresented: Binding(
            get: { target != nil }, set: { if !$0 { target = nil } }
        ), titleVisibility: .visible, presenting: target) { device in
            Button("确认退出「" + device.device + "」", role: .destructive) {
                Task {
                    await store.runSaving {
                        try await store.revoke(device)
                        devices.removeAll { $0.id == device.id }
                    }
                }
            }
        }
    }

    private func date(_ seconds: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .numeric, time: .shortened)
    }

    private func reload() async {
        await store.run { devices = try await store.devices() }
    }
}

struct SecretEditor: View {
    enum Mode: Equatable {
        case password, key, reset(String)

        var title: String {
            switch self {
            case .password: "修改密码"
            case .key: "生成个人恢复密钥"
            case .reset: "重设密码"
            }
        }
    }

    let mode: Mode
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var username = ""
    @State private var key = ""
    @State private var password = ""
    @State private var replacement = ""
    @State private var repeated = ""
    @State private var issued: String?
    @State private var confirm = false
    @State private var finished = false

    private var ready: Bool {
        guard mode == .key || ((8...128).contains(replacement.unicodeScalars.count)
                && !replacement.trimmed.isEmpty && replacement == repeated) else { return false }
        if case .reset = mode { return username.trimmed.validName && key.trimmed.uppercased().isFamilyCode(length: 32) }
        return !password.isEmpty
    }

    var body: some View {
        Form {
            if finished {
                if let issued {
                    Section("请立即单独保存，仅本次显示") {
                        Text(issued).monospaced().textSelection(.enabled).privacySensitive()
                    }
                } else {
                    Text(mode == .key ? "密钥已隐藏。如未保存，请重新生成。" : "密码已更新，旧恢复密钥已失效。")
                }
            } else {
                Section {
                    if case .reset(let address) = mode {
                        Text(address).font(.footnote).foregroundStyle(.secondary)
                        TextField("个人账号", text: $username).textInputAutocapitalization(.never)
                        SecureField("32 位个人恢复密钥", text: $key)
                    } else {
                        SecureField("当前密码", text: $password).textContentType(.password)
                    }
                    if mode != .key {
                        SecureField("新密码（8 到 128 位）", text: $replacement).textContentType(.newPassword)
                        SecureField("再次输入新密码", text: $repeated).textContentType(.newPassword)
                    }
                } footer: {
                    if mode == .key {
                        Text("新密钥会取代旧密钥。它可重设个人密码，与家庭管理恢复码分开保管。")
                    } else if mode == .password {
                        Text("修改后其他设备将退出，个人恢复密钥同时失效。")
                    } else {
                        Text("重设后所有设备将退出。请返回登录页使用新密码。没有预先保存的个人密钥，无法通过昵称找回。")
                    }
                }
                Button(mode.title) { confirm = true }.disabled(!ready)
            }
        }
        .navigationTitle(mode.title)
        .disabled(store.busy)
        .navigationBarBackButtonHidden(store.saving)
        .onChange(of: phase) { _, state in
            if state != .active { issued = nil }
        }
        .confirmationDialog(mode.title + "？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认" + mode.title, role: .destructive) {
                Task {
                    await store.runSaving {
                        if case .reset(let server) = mode {
                            try await store.recoverPassword(server, username: username, key: key, password: replacement)
                        } else {
                            let value = try await store.changeSecret(password: password, newPassword: mode == .key ? nil : replacement)
                            if phase == .active { issued = value }
                        }
                        finished = true
                        key = ""
                        password = ""
                        replacement = ""
                        repeated = ""
                    }
                }
            }
        }
    }
}
