import SwiftUI

// 仅首次建家或本机凭据保存失败时出现，不展示明文，也不阻塞第一笔记账。
struct SessionNotice: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize
    let openFamily: () -> Void

    var body: some View {
        if store.needsCredentialSave || store.showRecoveryReminder {
            let layout = typeSize.ledgerRow(spacing: 8)
            layout {
                if store.needsCredentialSave {
                    Text("本机登录信息未保存")
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Button(action: store.retryCredentialSave) {
                        Text("重试保存").frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("session.retrySave")
                } else {
                    Button(action: openFamily) {
                        Label("记得保存管理恢复码", systemImage: "lock.shield")
                            .frame(minHeight: 44)
                    }
                    .accessibilityHint("打开我的家庭，点查看管理恢复码后可单独保存")
                    .accessibilityIdentifier("session.recovery")
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Button(action: store.deferRecoveryReminder) {
                        Text("稍后").frame(minWidth: 44, minHeight: 44)
                    }
                    .foregroundStyle(LedgerStyle.secondary)
                    .accessibilityIdentifier("session.later")
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .background { LedgerPaper(tone: .honey, radius: 22) }
            .padding(.horizontal, 18)
            .disabled(store.busy)
            .ledgerMotion(.feedback, value: store.needsCredentialSave)
        }
    }
}

struct FamilyView: View {
    private enum VisibleCode { case invite, recovery }

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pending: FamilyAction?
    @State private var verified = false
    @State private var visibleCode: VisibleCode?
    @State private var inviteUpdated = false
    @State private var recoveryUpdated = false
    @State private var privacy = false
    let session: Session

    private var current: Session { store.session ?? session }

    var body: some View {
        NavigationStack {
            List {
                members.listRowBackground(LedgerRowBackground(tone: .blue))
                if current.personal == true || current.link != nil {
                    SpaceSettings(session: current).listRowBackground(LedgerRowBackground())
                }
                if current.personal != true, verified, store.family?.owner == true, store.session?.owner == true {
                    invitation.listRowBackground(LedgerRowBackground())
                    recovery.listRowBackground(LedgerRowBackground())
                }
                if store.allows(.write) || store.allows(.export) {
                    Section("记账设置") {
                        if store.allows(.write) { CatalogLinks() }
                        if store.allows(.import) || store.allows(.export) {
                            NavigationLink {
                                ExcelView()
                            } label: {
                                Label("Excel 导入与导出", systemImage: "tablecells")
                            }
                            .accessibilityIdentifier("settings.excel")
                        }
                    }
                    .listRowBackground(LedgerRowBackground())
                }
                preferences.listRowBackground(LedgerRowBackground())
                if verified, let info = store.family {
                    if info.access != nil, current.personal == true {
                        NavigationLink { AccountSecurity() } label: {
                            Label("账号与设备", systemImage: "lock.shield")
                        }
                        .accessibilityIdentifier("account.security")
                        .listRowBackground(LedgerRowBackground())
                    }
                    if info.access != nil, store.spaces.hasLocal, store.allows(.import) {
                        NavigationLink { BookCopyView() } label: {
                            Label("复制本机账本到此空间", systemImage: "doc.on.doc")
                        }
                        .accessibilityIdentifier("copy.open")
                        .listRowBackground(LedgerRowBackground())
                    }
                    deletion(info).listRowBackground(LedgerRowBackground())
                }
            }
            .disabled(store.busy)
            .listSectionSpacing(16)
            .scrollContentBackground(.hidden)
            .ledgerScene()
            .navigationTitle(current.personal == true ? "个人设置" : "我的家庭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.slowOperation {
                        ProgressView()
                    } else {
                        Button("本机账本") {
                            Task { await store.run { try await store.useLocal() } }
                        }
                        .disabled(store.busy)
                        .accessibilityHint("切换到独立保存的本机账本，不会复制云端账目")
                        .accessibilityIdentifier("space.local")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(store.busy)
                        .accessibilityIdentifier("family.done")
                }
            }
            .task {
                await Task.yield()
                if !Task.isCancelled { await load() }
            }
            .refreshable { await load() }
            .interactiveDismissDisabled(store.busy)
            .onChange(of: phase) { _, phase in
                if phase != .active {
                    verified = false
                    visibleCode = nil
                    pending = nil
                } else {
                    Task { await load() }
                }
            }
            .sheet(isPresented: $privacy) { PrivacyView().ledgerSheet() }
            .confirmationDialog(pending?.warning ?? "", isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending) { action in
                Button(action.title, role: .destructive) { perform(action) }
                Button("取消", role: .cancel) {}
            }
        }
        .reportErrors(store)
    }

    private var members: some View {
        Section(current.personal == true ? "个人账号" : "家庭成员") {
            if verified, let info = store.family {
                if let profile = info.profile {
                    NavigationLink { FamilyManagement(profile: profile) } label: {
                        Label(profile.title, systemImage: profile.avatar)
                        Spacer()
                        Text(profile.successor == info.access?.id ? "接受管理权" : "资料与权限")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("family.manage")
                }
                let names = Dictionary(grouping: info.members, by: \.name)
                ForEach(info.members) { member in
                    HStack(spacing: 12) {
                        Image(systemName: member.owner ? "house.fill" : "person.fill")
                            .font(.headline)
                            .frame(width: 40, height: 40)
                            .foregroundStyle(member.owner ? LedgerStyle.onAccent : LedgerStyle.accent)
                            .ledgerDisc(tone: LedgerTone.lilac.face, selected: member.owner)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(member.name).font(.headline).foregroundStyle(LedgerStyle.ink)
                            if (names[member.name]?.count ?? 0) > 1 {
                                Text("尾号 \(member.id.suffix(6))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if info.authorizations?[member.id]?.admin == true {
                            Text("管理员").font(.footnote).foregroundStyle(.secondary)
                        }
                        if member.current { Text("我").font(.footnote).foregroundStyle(.secondary) }
                        Spacer(minLength: 2)
                        if current.personal == true {
                            Text("仅自己可见").font(.footnote).foregroundStyle(.secondary)
                        } else if member.owner {
                            Text("创建者").font(.footnote.weight(.medium)).foregroundStyle(LedgerStyle.accent)
                        } else if store.canRemove(member) {
                            Button(role: .destructive) {
                                visibleCode = nil
                                pending = .remove(member, duplicate: (names[member.name]?.count ?? 0) > 1)
                            } label: {
                                Text("移除").font(.subheadline).frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityHint("移除" + member.name + "并更新邀请码")
                        }
                    }
                    .padding(.vertical, 3)
                }
            } else if store.busy {
                ProgressView("正在读取成员")
                    .frame(minHeight: 46)
            } else {
                Button("重新读取成员", systemImage: "arrow.clockwise") { Task { await load() } }
            }
        }
        .listRowSeparator(.hidden)
        .ledgerMotion(.feedback, value: store.busy && !verified)
        .ledgerMotion(value: store.family?.members.count)
    }

    // 显示和分享使用不同入口，避免为邀请家人而先在屏幕上露出明文。
    private var invitation: some View {
        Section {
            if current.code.isEmpty {
                Text("此设备没有保存邀请码。更新后可邀请家人，旧码将失效。").font(.subheadline)
                rotateInvite
            } else if current.invitePending == true {
                Label("还无法确认上次更新结果，请重新生成邀请码。", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                rotateInvite
            } else {
                if let invitation = current.invitationText {
                    ShareLink(item: invitation) {
                        Label(inviteUpdated ? "重新邀请家人" : "邀请家人", systemImage: "person.badge.plus")
                            .font(.headline)
                            .ledgerReplacement(inviteUpdated)
                    }
                    .accessibilityIdentifier(inviteUpdated ? "family.reinvite" : "family.share")
                }
                let actions = typeSize.ledgerRow()
                actions {
                    Button {
                        visibleCode = visibleCode == .invite ? nil : .invite
                    } label: {
                        Text(visibleCode == .invite ? "隐藏邀请码" : "查看邀请码").frame(minHeight: 44)
                            .ledgerReplacement(visibleCode == .invite)
                    }
                    .accessibilityIdentifier("family.invite")
                    if !typeSize.isAccessibilitySize { Spacer() }
                    rotateInvite
                }
                .buttonStyle(.borderless)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(LedgerStyle.secondary)
                if visibleCode == .invite { secret(current.code) }
            }
        } footer: {
            if let scope = store.family?.profile?.invitation {
                let labels = Capability.allCases.filter(scope.contains).map(\.title)
                Text("新成员权限 · " + (labels.isEmpty ? "暂无业务权限" : labels.joined(separator: "、")))
            }
            Text(inviteUpdated && current.invitePending != true
                 ? "邀请码已更新，旧码已失效。请只分享给家人。"
                 : "持码人可加入家庭。请先核对「资料与权限」中的邀请范围，只分享给家人。")
                .ledgerReplacement(inviteUpdated)
        }
        .listRowSeparator(.hidden)
    }

    private var rotateInvite: some View {
        Button {
            visibleCode = nil
            pending = .invite
        } label: {
            Text("更新邀请码").frame(minHeight: 44)
        }
        .accessibilityIdentifier("family.rotateInvite")
    }

    private var recovery: some View {
        Section {
            if let code = current.recoveryCode {
                HStack {
                    Button {
                        visibleCode = visibleCode == .recovery ? nil : .recovery
                    } label: {
                        Label(visibleCode == .recovery ? "隐藏恢复码" : "查看管理恢复码", systemImage: "lock.shield")
                            .frame(minHeight: 44)
                            .ledgerReplacement(visibleCode == .recovery)
                    }
                    .accessibilityIdentifier("family.recovery")
                    Spacer()
                    // 更新恢复码时无需先展示旧码。
                    Menu {
                        Button("更新恢复码", systemImage: "arrow.triangle.2.circlepath") {
                            visibleCode = nil
                            pending = .recovery
                        }
                            .accessibilityIdentifier("family.rotateRecovery")
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .accessibilityLabel("管理恢复码")
                }
                .buttonStyle(.borderless)
                if visibleCode == .recovery { secret(code) }
            } else {
                Button("生成恢复码", systemImage: "key") {
                    visibleCode = nil
                    pending = .recovery
                }
                    .accessibilityIdentifier("family.rotateRecovery")
            }
        } footer: {
            Text(recoveryUpdated
                 ? "恢复码已更新。请查看新码，单独保存，别发给家人。"
                 : "仅限创建者换机使用，请单独保管。旧设备丢失后请及时更新。")
                .ledgerReplacement(recoveryUpdated)
        }
        .listRowSeparator(.hidden)
    }

    private func secret(_ value: String) -> some View {
        Text(value)
            .font(.body.monospaced())
            .foregroundStyle(LedgerStyle.ink)
            .textSelection(.enabled)
            .privacySensitive()
            .fixedSize(horizontal: false, vertical: true)
            // 仅按钮文案淡换。收起或切到后台时，明文必须立即消失。
            .transition(.identity)
    }

    private var preferences: some View {
        Section("这台设备") {
            if store.needsCredentialSave {
                Button("重试保存本机登录信息", systemImage: "arrow.clockwise", action: store.retryCredentialSave)
                    .accessibilityIdentifier("family.retrySave")
            }
            DevicePreferences()
            Button("隐私与数据说明", systemImage: "hand.raised") {
                visibleCode = nil
                privacy = true
            }
            if current.link == nil && current.personal != true && current.owner != false && current.recoveryCode == nil {
                Text("创建者需联网生成并保存恢复码，再退出这台设备。")
                    .font(.footnote)
            } else {
                Button("退出此设备", systemImage: "rectangle.portrait.and.arrow.right") {
                    visibleCode = nil
                    pending = current.personal == true || current.link != nil ? .leavePersonal : .leave(current.owner == true)
                }
                .accessibilityIdentifier("family.leave")
            }
        }
        .listRowSeparator(.hidden)
        .ledgerMotion(.feedback, value: store.needsCredentialSave)
    }

    private func deletionTitle(_ info: FamilyInfo) -> String {
        info.owner ? "注销并删除家庭账本" : "注销我的成员身份"
    }

    private func deletion(_ info: FamilyInfo) -> some View {
        Section {
            Button(role: .destructive) {
                visibleCode = nil
                if info.owner {
                    Task {
                        await store.run {
                            let warning = try await store.familyDeletionWarning()
                            guard verified, phase == .active else { return }
                            // 确认内容和版本必须来自同一次核对，避免误删提示后新增的账目。
                            pending = .delete(warning, version: store.snapshot?.version)
                        }
                    }
                } else {
                    pending = .delete("注销后无法再访问家庭账本。已记流水和备注会保留，昵称会隐藏。", version: nil)
                }
            } label: {
                Label(current.personal == true ? "注销并删除个人账本" : deletionTitle(info), systemImage: "trash")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled((info.owner && info.members.count > 1) || info.links?.isEmpty == false)
            .accessibilityIdentifier("family.delete")
        } footer: {
            if info.links?.isEmpty == false {
                Text("请先进入关联的家庭，注销成员身份或删除自己创建的家庭，再注销个人账号。")
            } else if info.owner && info.members.count > 1 {
                Text("删除家庭账本前，需先移除其他成员。")
            }
        }
        .listRowSeparator(.hidden)
    }

    private func load() async {
        await store.run {
            verified = false
            visibleCode = nil
            inviteUpdated = false
            try await store.loadFamily()
            verified = phase == .active
            if verified { store.deferRecoveryReminder() }
        }
    }

    private func perform(_ action: FamilyAction) {
        Task {
            await store.run {
                visibleCode = nil
                inviteUpdated = false
                switch action {
                case .remove(let member, _):
                    try await store.removeMember(member.id)
                    inviteUpdated = store.family?.owner == true
                case .invite:
                    try await store.rotateInvite()
                    inviteUpdated = true
                case .recovery:
                    recoveryUpdated = false
                    try await store.rotateRecovery()
                    // 更新成功也不自动亮出明文，查看和隐藏由同一个按钮完成。
                    recoveryUpdated = true
                case .leave, .leavePersonal:
                    try await store.signOut()
                case .delete(_, let version):
                    try await store.deleteAccount(confirmedVersion: version)
                }
            }
        }
    }
}

// 所有会影响其他设备或造成数据删除的操作都需要二次确认。
private enum FamilyAction {
    case remove(Member, duplicate: Bool), invite, recovery, leave(Bool), leavePersonal, delete(String, version: UUID?)

    var title: String {
        switch self {
        case .remove: return "确认移除"
        case .invite, .recovery: return "确认更新"
        case .leave, .leavePersonal: return "确认退出"
        case .delete: return "确认注销"
        }
    }

    var warning: String {
        switch self {
        case .remove(let member, let duplicate):
            let suffix = duplicate ? "（尾号 \(member.id.suffix(6))）" : ""
            return "移除「\(member.name)」\(suffix)？原邀请码将失效，历史流水保留并隐藏昵称。"
        case .invite:
            return "原邀请码将立即失效，已加入的家人不受影响。"
        case .recovery:
            return "旧恢复码将失效，请立即妥善保存新码。"
        case .leavePersonal:
            return "个人和家庭账本都会保留。重新登录可切换空间，本机保存的邀请码和恢复码将清除。"
        case .leave(let owner):
            return owner ? "请先保存管理恢复码。退出后需要它才能恢复管理权限。" : "退出将使当前设备的登录失效。再次加入需要有效邀请码。"
        case .delete(let warning, _):
            return warning
        }
    }
}
