import SwiftUI
import UniformTypeIdentifiers

struct BackupDocument: FileDocument {
    static let type = UTType(exportedAs: "com.masklong.xiaolu.backup", conformingTo: .data)
    static var readableContentTypes: [UTType] { [type] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= LocalBackup.limit else {
            throw LocalIssue("请选择不超过 64 MB 的小鹿备份。")
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    @concurrent static func read(_ url: URL) async throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            if let data = try handle.read(upToCount: LocalBackup.limit + 1),
               !data.isEmpty, data.count <= LocalBackup.limit { return data }
        } catch {
            throw LocalIssue("无法读取文件，请检查文件位置与访问权限。")
        }
        throw LocalIssue("请选择不超过 64 MB 的小鹿备份。")
    }
}

// 文件只在用户选定后读取，二次确认前不修改原库。口令仅存在于这次表单。
struct LocalBackupView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var repeated = ""
    @State private var export: BackupDocument?
    @State private var picking = false
    @State private var selection: URL?
    @State private var confirming = false
    @State private var message: String?
    let restoring: Bool

    var body: some View {
        Form {
            if restoring {
                Section {
                    Button("选择加密备份", systemImage: "folder") { picking = true }
                        .accessibilityIdentifier("backup.select")
                    if let selection { Text(selection.lastPathComponent).font(.footnote) }
                } footer: {
                    Text("恢复会替换本机全部账本、分类、账户、预算和待办。云端账本不受影响。建议先备份当前数据。")
                }
                .listRowBackground(LedgerRowBackground())
            }
            Section {
                SecureField(restoring ? "原备份口令" : "备份口令（至少 8 个字符）", text: $password)
                    .accessibilityIdentifier("backup.password")
                if !restoring {
                    SecureField("再次输入口令", text: $repeated).accessibilityIdentifier("backup.repeat")
                }
            } footer: {
                if restoring {
                    Text("口令错误或文件损坏时不会替换本机账本。")
                } else {
                    Text("导出本机全部账本、账户、流水、预算、分类图标和待办历史，包含隐藏金额。请在文件面板选择可信位置。口令无法找回，请单独保管。")
                }
            }
            .listRowBackground(LedgerRowBackground())
            Section {
                if restoring {
                    Button("恢复本机账本") { confirming = true }
                        .disabled(selection == nil || password.isEmpty)
                        .accessibilityIdentifier("backup.restore")
                } else {
                    Button("加密并选择保存位置") { createBackup() }
                        .disabled(password.trimmed.count < 8 || password != repeated)
                        .accessibilityIdentifier("backup.export")
                }
                if store.slowOperation { ProgressView("正在处理备份…") }
                if let message { Text(message).foregroundStyle(LedgerStyle.secondary) }
            }
            .listRowBackground(LedgerRowBackground(tone: .mint))
        }
        .disabled(store.busy)
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .navigationTitle(restoring ? "从备份恢复" : "加密备份")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(store.busy)
        .interactiveDismissDisabled(store.busy)
        .toolbar {
            if !store.hasSpace {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(store.busy) }
            }
        }
        .fileExporter(isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                      document: export, contentType: BackupDocument.type,
                      defaultFilename: "小鹿本机账本-" + LedgerDate.key(Date())) { result in
            switch result {
            case .success:
                message = "加密备份已保存。"
                password = ""
                repeated = ""
            case .failure: store.error = "未保存备份，请重试。"
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [BackupDocument.type]) { result in
            switch result {
            case .success(let url): selection = url
            case .failure: store.error = "无法打开文件，请重新选择。"
            }
        }
        .confirmationDialog("替换全部本机账本和待办？当前数据将被覆盖，无法撤销。", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("确认替换本机数据", role: .destructive) { restore() }
            Button("取消", role: .cancel) {}
        }
        .reportErrors(store)
    }

    private func createBackup() {
        let expected = store.visit
        Task {
            await store.run {
                guard expected == store.visit, expected.local else { throw CancellationError() }
                message = nil
                let backup = try await store.spaces.localAccess().backup(password: password)
                guard expected == store.visit else { throw CancellationError() }
                export = BackupDocument(data: backup)
            }
        }
    }

    private func restore() {
        guard let selection else { return }
        let expected = store.visit
        Task {
            await store.runSaving {
                let data = try await BackupDocument.read(selection)
                guard store.visit == expected, store.session == nil else { throw CancellationError() }
                try await store.restoreLocal(data, password: password)
                password = ""
                dismiss()
            }
        }
    }
}
