import SwiftUI

enum AccessMode: String, CaseIterable {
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

// 只识别本应用生成的完整邀请。输入框可能把换行改成空格或去掉换行。
struct FamilyAccessInput {
    let code: String
    private(set) var invitedServer: URL?
    private(set) var hint: String?

    init(_ text: String, mode: AccessMode) {
        let raw = text.trimmed
        guard mode != .create else {
            // 建家密钥由管理员指定，不能按邀请或恢复码的规则改写。
            code = raw
            return
        }
        if mode == .join, raw.hasPrefix("一起用小鹿记账") {
            let body = String(raw.dropFirst("一起用小鹿记账".count)).trimmed
            let parts = body.components(separatedBy: "邀请码 ")
            if parts.count == 2, parts[0].hasPrefix("家庭服务器 "),
               let base = try? Session.apiBase(String(parts[0].dropFirst("家庭服务器 ".count))),
               parts[1].trimmed.uppercased().isFamilyCode(length: 20) {
                invitedServer = base
                code = parts[1].trimmed.uppercased()
            } else {
                code = ""
                hint = "邀请内容不完整，请重新复制家人发来的整条邀请。"
            }
            return
        }
        let value = raw.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
        let length = mode == .join ? 20 : 32
        let title = mode == .join ? "邀请码" : "恢复码"
        if value.isFamilyCode(length: length) {
            code = value
            return
        }
        code = ""
        if raw.isEmpty { return }
        if !value.isFamilyCode(length: value.utf8.count) {
            hint = title + "只含数字和字母 A 到 F。"
        } else if value.count < length {
            hint = "\(title)还差 \(length - value.count) 位"
        } else {
            hint = "\(title)应为 \(length) 位，请检查是否多粘贴了内容。"
        }
    }

    // 整条邀请只允许发往其中声明的地址，切换站点需要本人确认。
    func destination(_ address: String, approved: URL?) -> String? {
        guard let invitedServer else { return address }
        guard invitedServer == (try? Session.apiBase(address)) || invitedServer == approved else { return nil }
        return invitedServer.absoluteString
    }
}

struct Welcome: View {
    private enum Field { case name, code, server }

    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mode = AccessMode.create
    @State private var address = Self.initialServer
    @State private var name = ""
    @State private var accessCode = ""
    @State private var showKey = false
    @State private var keyRequired = false
    @State private var codeIssue: String?
    @State private var showServer = false
    @State private var approvedServer: URL?
    @State private var addressIssue: String?
    @State private var privacy = false
    @FocusState private var focus: Field?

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

    private var input: FamilyAccessInput { FamilyAccessInput(accessCode, mode: mode) }

    private var serverEditable: Bool {
        // 本机调试、缺少预设地址或手动改过地址时，始终明确显示目标。
        showServer || address != Self.initialServer || (try? Session.apiBase(address))?.scheme != "https"
    }

    private var setupAddress: String? {
        guard mode == .create, !keyRequired, focus != .server,
              address == Self.initialServer, (try? Session.apiBase(address)) != nil else { return nil }
        return address
    }

    private var ready: Bool {
        let input = input
        guard let destination = input.destination(address, approved: approvedServer),
              !destination.trimmed.isEmpty, codeIssue == nil else { return false }
        switch mode {
        case .create: return name.trimmed.validName && (!keyRequired || !input.code.isEmpty)
        case .join: return name.trimmed.validName && !input.code.isEmpty
        case .recover: return !input.code.isEmpty
        }
    }

    // 只响应表单结构变化，输入和键盘拖动沿用系统节奏。
    private struct FieldLayout: Equatable {
        let mode: AccessMode
        let showKey, keyRequired, serverEditable, showInvitation: Bool
        let showNameIssue, showAddressIssue, showCodeIssue: Bool
    }

    private var nameTooLong: Bool { name.trimmed.unicodeScalars.count > 32 }

    private var fieldLayout: FieldLayout {
        let input = input
        return FieldLayout(mode: mode, showKey: showKey, keyRequired: keyRequired, serverEditable: serverEditable,
                           showInvitation: input.invitedServer != nil, showNameIssue: nameTooLong,
                           showAddressIssue: addressIssue != nil, showCodeIssue: codeIssue != nil || input.hint != nil)
    }

    var body: some View {
        let layout = fieldLayout
        ScrollView {
            VStack(alignment: .leading, spacing: focus == nil ? 22 : 12) {
                // 小屏键盘弹起后给昵称、访问码和目标地址留出空间。
                if focus == nil { header }
                modeSelector
                    .onChange(of: mode) { _, _ in
                        focus = nil
                        accessCode = ""
                        showKey = mode == .create && keyRequired
                        codeIssue = nil
                        approvedServer = nil
                    }

                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 16) { fields }
                        .padding(18)
                        .ledgerPanel(radius: 22)
                    if mode == .recover {
                        Text("仅限创建者。恢复后，旧设备会退出，原邀请码会失效。已加入的家人不受影响。")
                            .font(.subheadline).lineSpacing(4)
                            .foregroundStyle(LedgerStyle.secondary)
                            .transition(.ledgerReveal)
                    }
                }
                .ledgerMotion(value: layout)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 22)
            .padding(.top, focus == nil ? 32 : 8)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            if focus == nil { actions.ledgerMotion(value: layout) }
        }
        .scrollDismissesKeyboard(.interactively)
        .clipped()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focus != nil { actions }
        }
        .disabled(store.busy)
        .task(id: setupAddress) {
            // 只探测预设服务。旧版本和网络异常保留提交时的明确拒绝提示。
            guard let target = setupAddress, await store.requiresCreateKey(at: target) == true,
                  !Task.isCancelled, setupAddress == target else { return }
            keyRequired = true
            showKey = true
        }
        .onChange(of: focus) { old, _ in
            if old == .server { validateAddress() }
        }
        .onChange(of: address) { previous, next in
            // 凭据跟随原来的服务器，切换目标时不能沿用原码。
            if (try? Session.apiBase(previous)) != (try? Session.apiBase(next)) {
                accessCode = ""
                approvedServer = nil
            }
            addressIssue = nil
            codeIssue = nil
            keyRequired = false
        }
        .onChange(of: accessCode) { _, _ in
            codeIssue = nil
            approvedServer = nil
        }
        .ledgerScene()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $privacy) { PrivacyView() }
    }

    // 辅助字号改为展开菜单，避免三个入口被挤成省略号。
    @ViewBuilder private var modeSelector: some View {
        let picker = Picker("使用方式", selection: $mode) {
            ForEach(AccessMode.allCases, id: \.self) { Text($0.rawValue) }
        }
        if typeSize.isAccessibilitySize {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private var header: some View {
        let row = typeSize.ledgerRow(spacing: 16)
        return row {
            if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
               let file = (primary["CFBundleIconFiles"] as? [String])?.last,
               let icon = UIImage(named: file) {
                Image(uiImage: icon).resizable()
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("小鹿记账")
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .foregroundStyle(LedgerStyle.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("和家人一起，记下每笔收支")
                    .font(.subheadline)
                    .foregroundStyle(LedgerStyle.secondary)
            }
        }
        .padding(.bottom, 8)
    }

    // 主操作始终留在键盘上方，辅助入口在收起键盘后显示。
    private var actions: some View {
        VStack(spacing: 6) {
            Button(action: submit) {
                ZStack {
                    Text(mode.action).font(.headline)
                        .ledgerReplacement(mode)
                        .opacity(store.slowOperation ? 0 : 1)
                    if store.slowOperation { ProgressView() }
                }
                .frame(maxWidth: .infinity)
                .ledgerMotion(.feedback, value: store.slowOperation)
            }
            .ledgerPrimaryButton()
            .disabled(!ready)
            .accessibilityLabel(store.slowOperation ? "正在连接家庭服务器" : mode.action)
            .accessibilityIdentifier("welcome.submit")
            if focus == nil {
                let row = typeSize.ledgerRow(spacing: 16)
                row {
                    Button { privacy = true } label: {
                        Label("隐私与数据说明", systemImage: "hand.raised").frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("welcome.privacy")
                    if !serverEditable && mode == .create && !showKey {
                        Button {
                            showServer = true
                        } label: {
                            Label("服务器设置", systemImage: "network").frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("welcome.settings")
                    }
                }
                .font(.footnote.weight(.medium))
            }
        }
        .frame(maxWidth: 460)
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(LedgerStyle.paper)
    }

    @ViewBuilder private var fields: some View {
        if mode != .recover {
            field("你的昵称", icon: "person.fill") {
                TextField("家人看到的名字", text: $name)
                    .textContentType(.nickname)
                    .focused($focus, equals: .name)
                    .submitLabel(mode == .join || showKey ? .next : .done)
                    .onSubmit { focus = mode == .join || showKey ? .code : nil }
                    .accessibilityIdentifier("welcome.name")
            }
            if nameTooLong {
                Text("昵称最多 32\u{00A0}个字符").font(.footnote).foregroundStyle(.red)
            }
        }
        if mode == .join {
            codeField("家庭邀请码", icon: "envelope.fill", hint: "粘贴整条邀请或 20\u{00A0}位邀请码", id: "welcome.invite")
        } else if mode == .recover {
            codeField("管理恢复码", icon: "lock.shield.fill", hint: "创建者保存的 32\u{00A0}位恢复码", id: "welcome.recovery")
        }

        serverSettings
        if mode == .create {
            if !keyRequired {
                Button {
                    showKey.toggle()
                    if showKey {
                        focus = .code
                    } else {
                        accessCode = ""
                        focus = nil
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "key").frame(width: 24)
                        Text(showKey ? "清除并收起密钥" : "我有建家密钥")
                            .ledgerReplacement(showKey)
                        Spacer()
                        LedgerChevron(expanded: showKey).font(.caption.bold())
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("welcome.key.toggle")
            }
            if showKey {
                if let codeIssue {
                    Text(codeIssue)
                        .font(.footnote).foregroundStyle(.red).lineSpacing(3)
                        .accessibilityIdentifier("welcome.keyIssue")
                }
                codeField("建家密钥", icon: "lock.fill", hint: "由服务器管理员提供", id: "welcome.key")
            }
        }
    }

    @ViewBuilder private var serverSettings: some View {
        if let server = input.invitedServer, server != (try? Session.apiBase(address)) {
            let approved = approvedServer == server
            VStack(alignment: .leading, spacing: 4) {
                Text(approved ? "将加入这台家庭服务器" : "邀请来自另一台服务器，请先向家人核对地址。")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
                    .ledgerReplacement(approved)
                Text(verbatim: server.deletingLastPathComponent().absoluteString)
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Button(approved ? "取消使用邀请地址" : "使用邀请地址") {
                    approvedServer = approved ? nil : server
                }
                .frame(minHeight: 44)
                .ledgerReplacement(approved)
                .accessibilityIdentifier("welcome.invitedServer")
            }
        } else if !serverEditable, mode != .create || showKey {
            Button {
                showServer = true
                focus = .server
            } label: {
                Label("家庭服务器 " + address, systemImage: "network")
                    .font(.footnote).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .accessibilityHint("更改地址会清空已填的密钥或访问码")
            .accessibilityIdentifier("welcome.settings")
        } else if serverEditable {
            field("家庭服务器", icon: "network") {
                TextField("请输入 HTTPS 地址", text: $address)
                    .keyboardType(.URL)
                    .focused($focus, equals: .server)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .accessibilityIdentifier("welcome.server")
            }
            if let addressIssue {
                Text(addressIssue).font(.footnote).foregroundStyle(.red).lineSpacing(3)
                    .accessibilityIdentifier("welcome.addressIssue")
            }
            if (try? Session.apiBase(Self.initialServer))?.scheme == "https" {
                Button(address == Self.initialServer ? "收起设置" : "恢复默认地址") {
                    address = Self.initialServer
                    showServer = false
                    focus = nil
                }
                .font(.subheadline).frame(minHeight: 44)
                .accessibilityIdentifier("welcome.resetServer")
            }
        }
    }

    // 家庭访问码使用安全输入，避免与昵称一起被识别为账号密码。
    @ViewBuilder private func codeField(_ title: String, icon: String, hint: String, id: String) -> some View {
        field(title, icon: icon) {
            SecureField(hint, text: $accessCode)
                .textContentType(.oneTimeCode)
                .focused($focus, equals: .code)
                .submitLabel(.done)
                .onSubmit { focus = nil }
                .accessibilityIdentifier(id)
        }
        // 凭据切换或收起时立即移除旧输入框，不保留离场副本。
        .transition(.asymmetric(insertion: .opacity, removal: .identity))
        .task(id: codeIssue) {
            // 旧服务拒绝后才插入密钥框。等控件挂载再定位，避免把焦点交给禁用中的表单。
            if codeIssue != nil && !store.busy { focus = .code }
        }
        if mode != .create, let message = codeIssue ?? input.hint {
            Text(message).font(.footnote).lineSpacing(3)
                .foregroundStyle(codeIssue == nil ? LedgerStyle.secondary : LedgerStyle.coral)
                .accessibilityIdentifier("welcome.codeIssue")
        }
    }

    private func field<Content: View>(_ label: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(LedgerStyle.accent)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(LedgerStyle.secondary)
                content()
                    .accessibilityLabel(label)
                    .foregroundStyle(LedgerStyle.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
            }
        }
    }

    private func validateAddress(_ destination: String? = nil) {
        do {
            _ = try Session.apiBase(destination ?? address)
            addressIssue = nil
        } catch {
            addressIssue = (error as? Failure)?.message ?? "请检查服务器地址"
        }
    }

    private func submit() {
        let input = input
        guard !store.busy, ready, let destination = input.destination(address, approved: approvedServer) else { return }
        validateAddress(destination)
        guard addressIssue == nil else {
            focus = .server
            return
        }
        focus = nil
        Task { [mode, name] in
            await store.run {
                do {
                    switch mode {
                    case .create:
                        try await store.enter(destination, name, nil, createKey: input.code)
                    case .join:
                        try await store.enter(destination, name, input.code)
                    case .recover:
                        try await store.recover(destination, input.code)
                    }
                    accessCode = ""
                } catch let failure as Failure where failure.status == 403 {
                    if mode == .create {
                        showKey = true
                        keyRequired = true
                        codeIssue = input.code.isEmpty ? "创建家庭需要建家密钥，请向管理员索取。" : "密钥不正确，请向管理员核对。"
                    } else {
                        codeIssue = failure.message
                    }
                }
            }
        }
    }
}

struct PrivacyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    topic("谁能看到账目", icon: "person.2.fill",
                          "昵称、账本、收支、预算和账户余额保存在家庭服务器上。家庭成员都能查看和修改账目。",
                          "请只连接可信服务器，备注里不要写密码、卡号等敏感信息。")
                    topic("设备与邀请", icon: "key.fill",
                          "登录凭据保存在这台设备的钥匙串中。只有创建者可以在家庭页分享邀请码、移除成员或更新恢复码。",
                          "恢复码代表管理权限，请单独保管。")
                    topic("退出与删除", icon: "rectangle.portrait.and.arrow.right",
                          "退出只清除本机登录。成员注销后失去访问权限，历史流水和备注保留，昵称会隐藏。",
                          "创建者须先移除其他成员。注销后，整个家庭账本会从在线数据库中删除。",
                          "历史备份由家庭服务器管理员管理。如需清理备份，请联系提供服务器地址的家人。")
                    topic("数据用途", icon: "hand.raised.fill",
                          "小鹿记账只向指定服务器发送记账、预算、资产和家庭管理所需的数据。不接入广告或第三方统计，也不读取银行卡、通讯录或位置。")
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .ledgerScene()
            .navigationTitle("隐私与数据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func topic(_ title: String, icon: String, _ paragraphs: String...) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline).foregroundStyle(LedgerStyle.accent)
                .accessibilityAddTraits(.isHeader)
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.body).lineSpacing(5)
                    .foregroundStyle(LedgerStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
