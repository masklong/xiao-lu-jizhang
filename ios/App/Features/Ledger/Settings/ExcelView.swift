import SwiftUI
import UniformTypeIdentifiers

struct ExcelView: View {
    @EnvironmentObject private var store: Store
    @State private var export: LedgerExcel?
    @State private var importing = false
    @State private var selection: (document: LedgerExcel, preview: ExcelPreview)?
    @State private var message: String?

    var body: some View {
        List {
            Section {
                if store.allows(.export) {
                    Button("导出 Excel", systemImage: "square.and.arrow.up") {
                        message = nil
                        Task {
                            await store.run {
                                export = try LedgerExcel(data: await store.response("excel", "GET"))
                            }
                        }
                    }
                    .accessibilityIdentifier("excel.export")
                    // 导出与导入分别挂到不同视图，避免同一呈现位置的文件面板互相覆盖。
                    .fileExporter(isPresented: Binding(
                        get: { export != nil },
                        set: { if !$0 { export = nil } }
                    ), document: export, contentType: LedgerExcel.type, defaultFilename: "小鹿记账-" + store.assetScope) { result in
                        switch result {
                        case .success: message = "Excel 已保存。"
                        case .failure: store.error = "文件未保存，请重新导出。"
                        }
                    }
                }
                if store.allows(.import) {
                    Button("选择 Excel 文件", systemImage: "square.and.arrow.down") {
                        selection = nil
                        message = nil
                        importing = true
                    }
                    .accessibilityIdentifier("excel.select")
                }
            } header: {
                Text("当前空间 · " + store.assetScope)
            } footer: {
                Text("导出全部账本、账户、收支、预算、转账与调账及自定义设置。文件包含图标缩略图、真实金额和备注，请妥善保管。")
            }
            .listRowBackground(LedgerRowBackground())
            if let selection {
                if store.session?.personal != true {
                    Label("导入后，获授权的家庭成员可以查看或修改这些账目。", systemImage: "person.2")
                        .listRowBackground(LedgerRowBackground(tone: .honey))
                }
                Section("导入预览 · 新增或恢复") {
                    ForEach(ExcelPreview.labels, id: \.0) { key, label in
                        LabeledContent(label, value: String(selection.preview.counts[key] ?? 0))
                    }
                    if selection.preview.counts.values.contains(where: { $0 > 0 }) {
                        Button("确认导入到" + store.assetScope + "空间") {
                            Task {
                                await store.runSaving {
                                    self.selection = nil
                                    try await store.importExcel(selection.document, preview: selection.preview)
                                    message = "导入完成，账本已同步。"
                                }
                            }
                        }
                        .accessibilityIdentifier("excel.confirm")
                    } else {
                        Text("没有需要新增的数据。")
                    }
                    Button("取消导入", role: .cancel) { self.selection = nil }
                }
                .listRowBackground(LedgerRowBackground(tone: .mint))
            }
            if let message {
                Text(message).listRowBackground(LedgerRowBackground())
            }
            Section("导入说明") {
                Text("使用小鹿记账导出的 .xlsx 文件，保留六张表和表头。新增行可留空编号，账本和账户按名称关联。文件会发到当前服务器校验。")
                Text("收入只填一级。支出有二级时请填完整分类，如「餐饮 / 早餐」。新增行的「历史一级支出」留空。")
                Text("相同记录会跳过，冲突时整批取消。空空间会沿用文件中的主账本名称与图标。新增流水记在你的名下。")
            }
            .font(.subheadline)
            .foregroundStyle(LedgerStyle.secondary)
            .listRowBackground(LedgerRowBackground())
        }
        .disabled(store.busy)
        .navigationTitle("Excel 导入与导出")
        .navigationBarBackButtonHidden(store.busy)
        .scrollContentBackground(.hidden)
        .ledgerScene()
        .fileImporter(isPresented: $importing, allowedContentTypes: [LedgerExcel.type]) { result in
            guard case .success(let url) = result else {
                store.error = "无法打开文件，请重新选择。"
                return
            }
            let expected = store.visit
            Task {
                await store.run {
                    let document = try await LedgerExcel.read(url)
                    guard expected == store.visit else { throw CancellationError() }
                    selection = (document, try await store.previewExcel(document))
                }
            }
        }
    }
}
