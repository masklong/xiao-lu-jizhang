import SwiftUI

// 低频授权动作与日常家庭列表分开，确认时沿用进入编辑器时的成员和家庭版本。
struct FamilyManagement: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var avatar: String
    @State private var transition: String?
    @State private var profile: FamilyProfile

    init(profile: FamilyProfile) {
        _profile = State(initialValue: profile)
        _title = State(initialValue: profile.title)
        _avatar = State(initialValue: profile.avatar)
    }

    var body: some View {
        Form {
            if store.canEditProfile {
                Section("家庭资料") {
                    TextField("家庭名称", text: $title).accessibilityIdentifier("profile.title")
                    Picker("头像", selection: $avatar) {
                        ForEach(FamilyProfile.avatars, id: \.self) { image in
                            Image(systemName: image).tag(image)
                        }
                    }.pickerStyle(.segmented)
                    Button("保存家庭资料") {
                        var request = Store.FamilyChange(profile)
                        request.title = title.trimmed
                        request.avatar = avatar
                        save("profile", request)
                    }
                    .disabled(!title.trimmed.validName || (title.trimmed == profile.title && avatar == profile.avatar))
                    .accessibilityIdentifier("profile.save")
                }
            }
            if let info = store.family, let access = info.access {
                Section("我的权限 · " + access.role.title) {
                    if access.permissions.isEmpty { Text("暂无业务权限") }
                    ForEach(Capability.allCases.filter(access.permissions.contains)) { item in
                        Label(item.title, systemImage: "checkmark.circle")
                    }
                }
                if info.owner {
                    Section("邀请和授权") {
                        NavigationLink("新成员的邀请权限") {
                            GrantEditor(profile: profile, member: nil, permissions: profile.invitation, admin: false)
                        }.accessibilityIdentifier("family.inviteScope")
                        ForEach(info.members.filter { !$0.current }) { member in
                            if let grant = info.authorizations?[member.id] {
                                NavigationLink(member.name + " · " + member.id.suffix(6)) {
                                    GrantEditor(profile: profile, member: member, permissions: grant.permissions, admin: grant.admin)
                                }
                                .accessibilityIdentifier("family.permissions")
                            }
                        }
                    }
                    Section {
                        if let target = info.members.first(where: { $0.id == profile.successor }) {
                            Text("等待「" + target.name + "」接受管理权")
                            Button("取消转移", role: .destructive) { transition = "cancel" }
                        } else {
                            ForEach(info.members.filter { !$0.owner && info.authorizations?[$0.id]?.linked == true }) { member in
                                Button("转给「" + member.name + "」· " + member.id.suffix(6)) { transition = member.id }
                            }
                        }
                    } header: {
                        Text("转移管理权")
                    } footer: {
                        Text("仅可转给关联个人账号的成员。对方接受后获得创建者身份及全部业务权限，你将成为普通成员并保留原有业务权限。原邀请码和管理恢复码失效。")
                    }
                } else if profile.successor == access.id {
                    Section {
                        Button("接受家庭管理权") { transition = "accept" }
                    } footer: {
                        Text("接受后你将拥有管理权与全部业务权限。请重新生成并保管管理恢复码和邀请码。")
                    }
                }
            }
        }
        .disabled(store.busy)
        .navigationBarBackButtonHidden(store.saving)
        .navigationTitle("资料与权限")
        .onChange(of: store.family?.profile) { _, updated in
            // 资料未编辑时可接续子页保存后的修订。已有输入继续绑定原修订。
            guard let updated, title == profile.title, avatar == profile.avatar, transition == nil else { return }
            profile = updated
            title = updated.title
            avatar = updated.avatar
        }
        .confirmationDialog("确认更改管理权转移状态？", isPresented: Binding(
            get: { transition != nil }, set: { if !$0 { transition = nil } }
        ), titleVisibility: .visible, presenting: transition) { value in
            Button("确认", role: .destructive) {
                if value == "accept" || value == "cancel" {
                    save(value, Store.FamilyChange(profile))
                } else {
                    save("transfer", Store.FamilyChange(profile, member: value))
                }
            }
        }
    }

    private func save(_ action: String, _ request: Store.FamilyChange) {
        Task {
            await store.runSaving {
                try await store.manageFamily(action, request)
                dismiss()
            }
        }
    }
}

private struct GrantEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var profile: FamilyProfile
    let member: Member?
    @State var permissions: Set<Capability>
    @State var admin: Bool
    @State private var confirming = false

    var body: some View {
        Form {
            if member != nil {
                Section {
                    Toggle("管理员", isOn: $admin)
                } footer: {
                    Text("管理员可编辑家庭资料。成员管理和财务功能分别授权。")
                }
            }
            Section {
                ForEach(Capability.allCases.filter { member != nil || $0 != .members }) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { permissions.contains(item) },
                        set: { permissions = item.toggled($0, in: permissions) }
                    ))
                    .accessibilityIdentifier("grant." + item.id)
                }
                Button("清空业务权限") { permissions = [] }.accessibilityIdentifier("grant.none")
            } footer: {
                Text("选中时会补齐必需权限，关闭时一并关闭依赖项。资产修改和待办缴费同时需要记账、查看资产。仅生活待办可处理普通事项。")
            }
            Button(member == nil ? "更新邀请码" : "保存权限") { confirming = true }.accessibilityIdentifier("grant.save")
        }
        .disabled(store.busy)
        .navigationTitle(member?.name ?? "邀请权限")
        .navigationBarBackButtonHidden(store.saving)
        .confirmationDialog(member == nil ? "旧邀请码将失效，新加入成员按当前选择授权。" :
            "确认更新此成员？收紧权限会使原邀请码失效，并清空后续邀请的默认权限。",
            isPresented: $confirming, titleVisibility: .visible) {
            Button("确认授权", role: .destructive) {
                Task {
                    await store.runSaving {
                        if let member {
                            var change = Store.FamilyChange(profile, member: member.id)
                            change.role = admin ? .admin : .member
                            change.permissions = permissions
                            try await store.manageFamily("permissions", change)
                        } else {
                            try await store.rotateInvite(permissions: permissions, revision: profile.revision)
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}
