import SwiftUI

// 在当前服务器建立关联。邀请中的其他站点不能接收个人登录令牌。
struct SpaceSettings: View {
    @EnvironmentObject private var store: Store
    let session: Session

    var body: some View {
        Section {
            if session.personal == true {
                ForEach(store.family?.links ?? []) { link in
                    Button {
                        Task { await store.run { try store.switchFamily(link) } }
                    } label: {
                        HStack {
                            Label(link.title ?? "家庭账本", systemImage: link.avatar ?? "house")
                            Spacer()
                            let role = link.admin == true ? "管理员" : "成员"
                            Text((link.owner ? "创建者" : role) + " · " + link.family.suffix(4))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("space.switch")
                }
                NavigationLink {
                    FamilyLinkEditor(joining: false)
                } label: {
                    Label("创建家庭", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("space.create")
                NavigationLink {
                    FamilyLinkEditor(joining: true)
                } label: {
                    Label("通过邀请码加入家庭", systemImage: "envelope")
                }
                .accessibilityIdentifier("space.join")
            } else {
                Button("切回个人账本", systemImage: "person.fill") {
                    Task { await store.run { try store.returnToPersonal() } }
                }
                .accessibilityIdentifier("space.personal")
            }
        } header: {
            Text("切换空间")
        } footer: {
            Text("个人账本和家庭账本分开保存，切换不会移动账目。")
        }
    }
}

private struct FamilyLinkEditor: View {
    @EnvironmentObject private var store: Store
    @FocusState private var focused: Bool
    @State private var name = ""
    @State private var invitation = ""
    @State private var requestID = UUID()
    let joining: Bool

    var body: some View {
        let input = FamilyAccessInput(invitation, mode: .join)
        let mismatch = input.invitedServer != nil && input.invitedServer != store.session?.base
        Form {
            Section {
                TextField("在家庭中的昵称", text: $name)
                    .textContentType(.nickname)
                    .accessibilityIdentifier("space.name")
                if joining {
                    SecureField("粘贴整条邀请或 20 位邀请码", text: $invitation)
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("space.code")
                }
            } footer: {
                if mismatch {
                    Text("邀请来自另一台服务器，无法关联到当前账号。")
                } else if let hint = input.hint {
                    Text(hint)
                } else {
                    Text("家人可看到你的昵称。家庭账目按权限共享，个人账本仅自己可见。")
                }
            }
            .focused($focused)
            .listRowBackground(LedgerRowBackground())
            Button(joining ? "加入家庭" : "创建家庭") {
                focused = false
                Task {
                    await store.runSaving {
                        try await store.linkFamily(name: name, code: joining ? input.code : nil, requestID: requestID)
                        invitation = ""
                    }
                }
            }
            .disabled(!name.trimmed.validName || mismatch || (joining && input.code.isEmpty))
            .accessibilityIdentifier("space.confirm")
            .listRowBackground(LedgerRowBackground())
        }
        .disabled(store.busy)
        .navigationTitle(joining ? "加入家庭" : "创建家庭")
        .navigationBarBackButtonHidden(store.saving)
        .scrollContentBackground(.hidden)
        .ledgerScene()
    }
}
