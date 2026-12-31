import SwiftUI

enum AccessMode: String, CaseIterable {
    case personal = "个人登录"
    case create = "创建家庭"
    case join = "加入家庭"
    case recover = "换机恢复"

    var action: String {
        switch self {
        case .personal: return "登录"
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
        guard mode == .join || mode == .recover else {
            code = ""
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
    private enum Field { case name, code, server, username, password }

    @EnvironmentObject private var store: Store
    @ObservedObject private var reminders = TodoReminders.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var mode = AccessMode.personal
    @State private var address = Self.initialServer
    @State private var name = ""
    @State private var accessCode = ""
    @State private var username = ""
    @State private var password = ""
    @State private var registering = false
    @State private var codeIssue: String?
    @State private var showServer = false
    @State private var approvedServer: URL?
    @State private var addressIssue: String?
    @State private var privacy = false
    @State private var restore = false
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

    private var actionTitle: String {
        registering ? "注册并登录" : mode.action
    }

    private var ready: Bool {
        let input = input
        guard let destination = input.destination(address, approved: approvedServer),
              !destination.trimmed.isEmpty, codeIssue == nil else { return false }
        switch mode {
        case .personal:
            return username.trimmed.validName && (8...128).contains(password.unicodeScalars.count)
                && !password.trimmed.isEmpty
        case .create: return name.trimmed.validName
        case .join: return name.trimmed.validName && !input.code.isEmpty
        case .recover: return !input.code.isEmpty
        }
    }

    // 只响应表单结构变化，输入和键盘拖动沿用系统节奏。
    private struct FieldLayout: Equatable {
        let mode: AccessMode
        let serverEditable, showInvitation: Bool
        let showNameIssue, showAddressIssue, showCodeIssue: Bool
    }

    private var nameTooLong: Bool { name.trimmed.unicodeScalars.count > 32 }

    private var fieldLayout: FieldLayout {
        let input = input
        return FieldLayout(mode: mode, serverEditable: serverEditable,
                           showInvitation: input.invitedServer != nil, showNameIssue: nameTooLong,
                           showAddressIssue: addressIssue != nil, showCodeIssue: codeIssue != nil || input.hint != nil)
    }

    var body: some View {
        let layout = fieldLayout
        ScrollView {
            VStack(alignment: .leading, spacing: focus == nil ? 22 : 12) {
                // 小屏键盘弹起后给昵称、访问码和目标地址留出空间。
                if focus == nil {
                    header
                    VStack(spacing: 8) {
                        Button {
                            Task { await store.run { try await store.useLocal() } }
                        } label: {
                            Label(store.spaces.hasLocal ? "打开本机账本" : "开始本地记账", systemImage: "iphone")
                                .font(.headline).frame(maxWidth: .infinity)
                        }
                        .ledgerPrimaryButton()
                        .accessibilityIdentifier("welcome.local")
                        Text("无需登录，数据仅保存在本机。卸载或丢失设备前请先导出加密备份。")
                            .font(.footnote).foregroundStyle(LedgerStyle.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                modeSelector
                    .onChange(of: mode) { _, _ in
                        focus = nil
                        accessCode = ""
                        password = ""
                        registering = false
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
            .padding(.top, focus == nil ? 18 : 8)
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
        .onChange(of: reminders.destination, initial: true) { _, id in
            // 退出云端后点击本机通知，仍可在未登录状态进入原计划。
            guard let id, id.hasPrefix("todo/local/"), !store.hasSpace, !restore else { return }
            Task {
                await store.run {
                    do {
                        try await store.followReminder("local")
                    } catch {
                        if reminders.destination == id { reminders.destination = nil }
                        throw error
                    }
                }
            }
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
            password = ""
        }
        .onChange(of: accessCode) { _, _ in
            codeIssue = nil
            approvedServer = nil
        }
        .ledgerScene()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $restore) {
            NavigationStack { LocalBackupView(restoring: true) }.ledgerSheet()
        }
        .sheet(isPresented: $privacy) { PrivacyView().ledgerSheet() }
    }

    private var modeSelector: some View {
        LedgerSegments(title: "使用方式", choices: AccessMode.allCases, selection: $mode) { $0.rawValue }
    }

    // 封面延续到登录后的账本架，窄屏键盘出现时仍让位给输入。
    private var header: some View {
        VStack(spacing: 8) {
            BookCover(symbol: "house.fill")
                .frame(width: typeSize.isAccessibilitySize ? 58 : 76)
                .padding(.bottom, 10)
            Text("小鹿记账")
                .font(.largeTitle.bold())
                .foregroundStyle(LedgerStyle.ink)
                .accessibilityAddTraits(.isHeader)
            Text("一个人记，也能和家人一起记")
                .font(.subheadline)
                .foregroundStyle(LedgerStyle.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    // 主操作始终留在键盘上方，辅助入口在收起键盘后显示。
    private var actions: some View {
        VStack(spacing: 6) {
            Button(action: submit) {
                ZStack {
                    Text(actionTitle).font(.headline)
                        .ledgerReplacement(mode)
                        .opacity(store.slowOperation ? 0 : 1)
                    if store.slowOperation { ProgressView() }
                }
                .frame(maxWidth: .infinity)
                .ledgerMotion(.feedback, value: store.slowOperation)
            }
            .ledgerPrimaryButton()
            .disabled(!ready)
            .accessibilityLabel(store.slowOperation ? "正在连接记账服务器" : actionTitle)
            .accessibilityIdentifier("welcome.submit")
            if focus == nil {
                if mode == .personal {
                    Button(registering ? "已有账号，直接登录" : "注册个人账号") {
                        registering.toggle()
                        password = ""
                    }
                    .accessibilityIdentifier("welcome.register")
                    .frame(minHeight: 44)
                }
                if mode == .personal && !registering {
                    NavigationLink("使用个人恢复密钥重设密码") { SecretEditor(mode: .reset(address)) }
                        .font(.footnote).frame(minHeight: 44)
                }
                Button("从本机备份恢复", systemImage: "arrow.counterclockwise") { restore = true }
                    .font(.footnote.weight(.medium)).frame(minHeight: 44)
                    .accessibilityIdentifier("welcome.restore")
                let row = typeSize.ledgerRow(spacing: 16)
                row {
                    Button { privacy = true } label: {
                        Label("隐私与数据说明", systemImage: "hand.raised").frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("welcome.privacy")
                    if !serverEditable && (mode == .create || mode == .personal) {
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
        if mode == .personal {
            field("账号", icon: "person.fill") {
                TextField("输入个人账号", text: $username)
                    .textContentType(.username)
                    .focused($focus, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    .accessibilityIdentifier("welcome.username")
            }
            field("密码", icon: "lock.fill") {
                SecureField("8 到 128 位密码", text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .accessibilityIdentifier("welcome.password")
            }
            if registering {
                Text("请妥善保存账号和密码。登录后可在个人设置中创建或加入家庭。")
                    .font(.footnote).foregroundStyle(LedgerStyle.secondary)
            }
        } else if mode != .recover {
            field("你的昵称", icon: "person.fill") {
                TextField("家人看到的名字", text: $name)
                    .textContentType(.nickname)
                    .focused($focus, equals: .name)
                    .submitLabel(mode == .join ? .next : .done)
                    .onSubmit { focus = mode == .join ? .code : nil }
                    .accessibilityIdentifier("welcome.name")
            }
            if nameTooLong {
                Text("昵称最多 32\u{00A0}个字符").font(.footnote).foregroundStyle(LedgerStyle.coral)
            }
        }
        if mode == .join {
            codeField("家庭邀请码", icon: "envelope.fill", hint: "粘贴整条邀请或 20\u{00A0}位邀请码", id: "welcome.invite")
        } else if mode == .recover {
            codeField("管理恢复码", icon: "lock.shield.fill", hint: "创建者保存的 32\u{00A0}位恢复码", id: "welcome.recovery")
        }

        serverSettings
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
        } else if !serverEditable, mode == .join || mode == .recover {
            Button {
                showServer = true
                focus = .server
            } label: {
                Label("家庭服务器 " + address, systemImage: "network")
                    .font(.footnote).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
            }
            .accessibilityHint("更改地址会清空已填的访问码")
            .accessibilityIdentifier("welcome.settings")
        } else if serverEditable {
            field("记账服务器", icon: "network") {
                TextField("请输入 HTTPS 地址", text: $address)
                    .keyboardType(.URL)
                    .focused($focus, equals: .server)
                    .submitLabel(.done)
                    .onSubmit { focus = nil }
                    .accessibilityIdentifier("welcome.server")
            }
            if let addressIssue {
                Text(addressIssue).font(.footnote).foregroundStyle(LedgerStyle.coral).lineSpacing(3)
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
            if codeIssue != nil && !store.busy { focus = .code }
        }
        if let message = codeIssue ?? input.hint {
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
        Task { [mode, name, username, password, registering] in
            await store.run {
                do {
                    switch mode {
                    case .personal:
                        try await store.login(destination, username: username, password: password, register: registering)
                    case .create:
                        try await store.enter(destination, name, nil)
                    case .join:
                        try await store.enter(destination, name, input.code)
                    case .recover:
                        try await store.recover(destination, input.code)
                    }
                    accessCode = ""
                } catch let failure as Failure where failure.status == 403 && (mode == .join || mode == .recover) {
                    codeIssue = failure.message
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
                    topic("本机账本", icon: "iphone",
                          "本机账目和待办保存在此设备，应用不会自动上传或合并。登录、退出和注销云端账号都不会删除本机账本。",
                          "账本目录排除系统备份。卸载应用或丢失设备可能导致数据无法找回。请主动导出加密备份，单独保管口令。")
                    topic("谁能看到账目", icon: "person.2.fill",
                          "个人账本保存在记账服务器，仅本人可访问。家庭账本与个人账本分开保存。",
                          "家庭成员按授权查看和修改家庭账目。仅在你确认复制后，所选本机账本的内容才会发送至目标空间。",
                          "请只连接可信服务器，备注里不要写密码、卡号等敏感信息。")
                    topic("设备与邀请", icon: "key.fill",
                          "登录凭据保存在这台设备的钥匙串中。创建者可授权管理成员，分享邀请和更新恢复码仅限创建者。",
                          "恢复码代表管理权限，请单独保管。")
                    topic("退出与删除", icon: "rectangle.portrait.and.arrow.right",
                          "退出注销当前设备会话。成员注销后失去访问权限，历史流水和备注保留，昵称会隐藏。",
                          "创建者须先移除其他成员。注销后，整个家庭账本会从在线数据库中删除。",
                          "历史备份由家庭服务器管理员管理。如需清理备份，请联系提供服务器地址的家人。")
                    topic("数据用途", icon: "hand.raised.fill",
                          "分类和账户类型可使用相册图片，云端空间只同步裁切后的缩略图。Excel 文件含图标、完整金额和备注，导入时会上传至当前记账服务器。导入家庭后，获财务授权的成员可查看。",
                          "云端登录与云端记账数据仅发送到指定服务器。不接入广告或第三方统计，也不读取银行卡、通讯录或位置。")
                }
                .padding(18)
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
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon).frame(width: 36, height: 36)
                    .ledgerDisc(tone: LedgerTone.blue.face)
            }
            .font(.headline).foregroundStyle(LedgerStyle.accent)
            .accessibilityAddTraits(.isHeader)
            ForEach(paragraphs, id: \.self) { paragraph in
                Text(paragraph)
                    .font(.body).lineSpacing(5)
                    .foregroundStyle(LedgerStyle.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .ledgerPanel()
    }
}
