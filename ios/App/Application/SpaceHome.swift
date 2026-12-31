import SwiftUI

// 本机启动不查询账号。每次进入云端都先取当前能力，未授权前不创建 Book 或账本任务。
struct SpaceHome: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var attempted = false

    var body: some View {
        Group {
            if store.isLocal {
                Book()
            } else if store.family == nil {
                VStack(spacing: 18) {
                    if attempted && !store.busy {
                        if store.needsCredentialSave {
                            Text("未能保存当前登录信息。请解锁设备后重试。")
                            Button("重试保存") { store.retryCredentialSave() }
                        } else {
                            Text("暂时无法核对空间权限")
                        }
                        Button("重新加载") { Task { await verify() } }.ledgerPrimaryButton()
                        Button("打开本机账本") { Task { await store.run { try await store.useLocal() } } }
                    } else {
                        ProgressView("正在核对空间权限")
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ledgerScene()
                .task { await verify() }
            } else if store.allows(.read) {
                Book()
            } else {
                FamilyHome()
            }
        }
        .task(id: phase) {
            guard phase == .active, !store.isLocal else { return }
            store.expireAccessIfNeeded()
            // 长时间停留在编辑器也能收到撤权。授权失效后整次访问及其草稿一起销毁。
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                store.expireAccessIfNeeded()
                guard !store.busy, store.family?.access != nil else { continue }
                do { try await store.loadFamily() }
                catch is CancellationError { continue }
                catch where store.session == nil { store.error = "登录已失效，请重新登录。" }
                catch { continue }
            }
        }
    }

    private func verify() async {
        await Task.yield()
        while store.busy {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard !Task.isCancelled, store.session != nil, store.family == nil else { return }
        await store.run { try await store.loadFamily() }
        attempted = true
    }
}

private struct FamilyHome: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var settings = false
    @State private var route: TodoRoute?

    var body: some View {
        GeometryReader { bounds in
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: store.family?.profile?.avatar ?? "house.fill")
                        .font(.largeTitle).frame(width: 90, height: 90)
                        .ledgerDisc(tone: LedgerTone.mint.face, selected: false)
                        .accessibilityHidden(true)
                    Text(store.family?.profile?.title ?? "我的家庭").font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("当前家庭未开放账目查看权限。").foregroundStyle(LedgerStyle.secondary)
                    if store.allows(.todos) {
                        Button("生活待办", systemImage: "checkmark.square") { route = TodoRoute() }
                            .ledgerPrimaryButton().accessibilityIdentifier("book.todos")
                    }
                    Button("家庭设置", systemImage: "person.2") { settings = true }
                        .frame(minHeight: 44).accessibilityIdentifier("book.family")
                    Button {
                        Task { await store.refresh() }
                    } label: {
                        Text("刷新权限").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(store.busy)
                    .accessibilityIdentifier("family.refreshAccess")
                }
                .padding(24)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: bounds.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .ledgerScene()
        .task {
            await Task.yield()
            if !Task.isCancelled { await store.refresh() }
        }
        .onChange(of: phase) { _, phase in
            if phase == .active && !settings { Task { await store.refresh() } }
        }
        .modifier(TodoNavigation(route: $route, blocked: settings))
        .sheet(isPresented: $settings) {
            if let session = store.session { FamilyView(session: session).ledgerSheet() }
        }
    }
}
