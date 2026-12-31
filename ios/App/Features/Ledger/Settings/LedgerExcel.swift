import SwiftUI
import UniformTypeIdentifiers

struct LedgerExcel: FileDocument {
    static let mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    static let type = UTType(filenameExtension: "xlsx") ?? UTType(importedAs: "org.openxmlformats.spreadsheetml.sheet")
    static var readableContentTypes: [UTType] { [type] }
    let data: Data

    init(data: Data) throws {
        guard data.count <= 8 * 1024 * 1024, data.starts(with: [80, 75, 3, 4]) else {
            throw Failure("请使用不超过 8 MB 的 Excel 工作簿（.xlsx）")
        }
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        try self.init(data: configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    @concurrent static func read(_ url: URL) async throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try Self(data: file.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data())
    }
}

struct ExcelPreview: Decodable {
    static let labels = [("books", "账本"), ("accounts", "资产账户"), ("entries", "收支流水"),
                         ("budgets", "预算"), ("movements", "转账与调账"), ("catalog", "自定义设置")]
    let version: UUID
    let counts: [String: Int]

    var valid: Bool {
        Set(counts.keys) == Set(Self.labels.map(\.0)) && counts.values.allSatisfy { (0...20_000).contains($0) }
    }
}

extension Store {
    func previewExcel(_ document: LedgerExcel) async throws -> ExcelPreview {
        let data = try await response("excel/preview", "POST", document.data)
        guard let preview = try? JSONDecoder().decode(ExcelPreview.self, from: data), preview.valid else {
            throw Failure.invalidResponse
        }
        return preview
    }

    func importExcel(_ document: LedgerExcel, preview: ExcelPreview) async throws {
        let expected = visit
        do {
            let data = try await response("excel/import", "POST", document.data, version: preview.version.uuidString.lowercased())
            let next = try await WorkspaceSnapshot.decode(data, previous: nil)
            guard visit == expected else { throw CancellationError() }
            guard next.version != nil, next.version != preview.version else { throw Failure.invalidResponse }
            try await confirmAccess(expected)
            try apply(next)
        } catch let failure as Failure where failure.uncertainWrite && expected == visit {
            try await syncWorkspace()
            throw Failure("未确认导入结果，已刷新账本。请重新预览同一文件核对，重复记录会跳过。")
        }
    }
}
