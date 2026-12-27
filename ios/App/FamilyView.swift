import SwiftUI

struct FamilyView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var pending: FamilyAction?
    @State private var verified = false
    @State private var showRecovery = false
    @State private var showInvite = false
    @State private var privacy = false
    let session: Session

    private var current: Session { store.session ?? session }

    var body: some View {
        NavigationStack {
            List {
                members
                if verified, store.family?.owner == true {
                    invitation
                    recovery
                }
                account
            }
            .disabled(store.busy)
            .scrollContentBackground(.hidden)
            .background(LedgerStyle.paper)
            .navigationTitle("我的家庭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.busy { ProgressView() }
                Button("完成") { dismiss() }
                    .disabled(store.busy)
                    .accessibilityIdentifier("family.done")
            }
            .task { await load() }
            .refreshable { await load() }
            .interactiveDismissDisabled(store.busy)
            .onChange(of: phase) { _, phase in
                if phase != .active {
                    verified = false
                    showRecovery = false
                    showInvite = false
                } else {
                    Task { await load() }
                }
            }
            .sheet(isPresented: $privacy) { PrivacyView() }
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
        Section("家庭成员") {
            if verified, let info = store.family {
                ForEach(info.members) { member in
                    HStack {
                        Image(systemName: member.owner ? "house.fill" : "person.fill")
                            .frame(width: 36, height: 36)
                            .foregroundStyle(LedgerStyle.forest)
                            .background(LedgerStyle.honey.opacity(member.owner ? 1 : 0.5), in: Circle())
                        VStack(alignment: .leading) {
                            Text(member.name)
                            if info.members.filter({ $0.name == member.name }).count > 1 {
                                Text("成员尾号 \(member.id.suffix(6))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if member.current { Text("我").foregroundStyle(.secondary) }
                        Spacer()
                        if member.owner {
                            Text("创建者").font(.footnote).foregroundStyle(.secondary)
                        } else if info.owner {
                            Button("移除", role: .destructive) { pending = .remove(member) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            } else if store.busy {
                ProgressView("正在读取成员")
            } else {
                Button("重新读取成员") { Task { await load() } }
            }
        }
    }

    private var invitation: some View {
        Section {
            if current.invitePending == true {
                Text("上次操作结果未确认，请先更新邀请码。").font(.footnote)
            } else {
                Button(showInvite ? "隐藏邀请码" : "查看邀请码") { showInvite.toggle() }
                    .accessibilityIdentifier("family.invite")
                if showInvite { secret(current.code) }
                ShareLink(item: "一起用小鹿记账\n家庭服务器 \(current.base.deletingLastPathComponent().absoluteString)\n邀请码 \(current.code)") {
                    Label("邀请家人", systemImage: "person.badge.plus")
                }
            }
            Button("更新邀请码") { pending = .invite }
                .accessibilityIdentifier("family.rotateInvite")
        } footer: {
            Text("仅分享给家人。持码人可以加入家庭并修改账目。")
        }
    }

    private var recovery: some View {
        Section {
            if let code = current.recoveryCode {
                Button(showRecovery ? "隐藏恢复码" : "查看管理恢复码") { showRecovery.toggle() }
                if showRecovery { secret(code) }
            }
            Button(current.recoveryCode == nil ? "生成恢复码" : "更新恢复码") { pending = .recovery }
        } footer: {
            Text("换机或退出前，请单独保存恢复码。旧设备丢失时，恢复后请立即更新恢复码。")
        }
    }

    private func secret(_ value: String) -> some View {
        Text(value)
            .font(.body.monospaced())
            .textSelection(.enabled)
            .privacySensitive()
            .fixedSize(horizontal: false, vertical: true)
    }

    private var account: some View {
        Section {
            Button("隐私与数据说明") { privacy = true }
            if current.owner != false && current.recoveryCode == nil {
                Text("请先联网确认身份。创建者需要生成并保存管理恢复码后再退出。")
                    .font(.footnote)
            } else {
                Button("退出此设备") { pending = .leave(current.owner == true) }
                    .accessibilityIdentifier("family.leave")
            }
            if verified, let info = store.family {
                Button(info.owner ? "注销并删除家庭账本" : "注销我的成员身份", role: .destructive) {
                    pending = .delete(info.owner)
                }
                .disabled(info.owner && info.members.count > 1)
                .accessibilityIdentifier("family.delete")
            }
        } footer: {
            if let info = store.family, info.owner && info.members.count > 1 {
                Text("删除家庭账本前，需先移除其他成员。")
            }
        }
    }

    private func load() async {
        await store.run {
            verified = false
            try await store.loadFamily()
            verified = phase == .active
        }
    }

    private func perform(_ action: FamilyAction) {
        Task {
            await store.run {
                switch action {
                case .remove(let member):
                    try await store.removeMember(member.id)
                case .invite:
                    try await store.rotateInvite()
                case .recovery:
                    try await store.rotateRecovery()
                    showRecovery = true
                case .leave:
                    store.leave()
                case .delete:
                    try await store.deleteAccount()
                }
            }
        }
    }
}

// 所有会影响其他设备或造成数据删除的操作都需要二次确认。
private enum FamilyAction {
    case remove(Member), invite, recovery, leave(Bool), delete(Bool)

    var title: String {
        switch self {
        case .remove: return "确认移除"
        case .invite, .recovery: return "确认更新"
        case .leave: return "确认退出"
        case .delete: return "确认注销"
        }
    }

    var warning: String {
        switch self {
        case .remove(let member):
            return "移除“\(member.name)”（尾号 \(member.id.suffix(6))）并更新邀请码？该成员的历史流水会保留并隐藏昵称。"
        case .invite:
            return "原邀请码将立即失效，已加入的家人不受影响。"
        case .recovery:
            return "旧恢复码将失效，请立即妥善保存新码。"
        case .leave(let owner):
            return owner ? "请先保存管理恢复码。退出后需要它才能恢复管理权限。" : "退出仅清除本机登录。再次加入需要有效邀请码。"
        case .delete(let owner):
            return owner ? "注销将永久删除家庭账本和全部流水。此操作无法撤销。" : "注销将撤销你的访问权限。已记流水和备注会保留，昵称将隐藏。"
        }
    }
}
