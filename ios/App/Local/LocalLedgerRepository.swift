import Foundation
import GRDB

// 操作已回滚时保留输入直接重试，不走远端的「结果不确定」分支。
struct LocalIssue: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }

    static let damaged = LocalIssue("本机账本不完整，原文件已保留。请检查存储或从加密备份恢复。")
    static let conflict = LocalIssue("记录已变化，请刷新后核对。")
    static let unavailable = LocalIssue("本机账本无法读写，请解锁设备、检查可用空间后重试。")
}

enum LocalCheckpoint: Equatable {
    case migration, movement, payment, beforeCommit, beforeActivation
}

// 目录按安装隔离。每次操作结束释放连接，不在锁屏期间保留打开的 SQLite 文件句柄。
actor LocalLedgerRepository: LedgerRepository {
    let directory: URL
    let checkpoint: (LocalCheckpoint) throws -> Void
    private let files = FileManager.default
    private var pointer: URL { directory.appendingPathComponent("current") }

    init(directory: URL, checkpoint: @escaping (LocalCheckpoint) throws -> Void = { _ in }) {
        self.directory = directory
        self.checkpoint = checkpoint
    }

    private func protect(_ file: URL) throws {
        var url = file
        try files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func protectDirectory() throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.complete])
        try protect(directory)
        for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try protect(file)
        }
    }

    // 指针指向最近通过独立连接回读的库。已有文件缺失、为空或版本未知均不能触发建库。
    func activeID() throws -> UUID {
        guard let text = try? String(contentsOf: pointer, encoding: .utf8),
              let id = UUID(uuidString: text) else { throw LocalIssue.damaged }
        return id
    }

    func file(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".sqlite")
    }

    private func access<T>(_ id: UUID, creating: Bool = false, _ action: (Database) throws -> T) throws -> T {
        let url = file(for: id)
        if !creating {
            guard let size = try files.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
                  size.intValue > 0 else { throw LocalIssue.damaged }
        }
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous=FULL; PRAGMA temp_store=MEMORY; PRAGMA trusted_schema=OFF")
        }
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        defer { try? queue.close() }
        try protect(url)
        return try queue.write { db in
            try LocalSchema.migrate(db, creating: creating ? id : nil, checkpoint: checkpoint)
            guard try String.fetchOne(db, sql: "SELECT space FROM metadata WHERE singleton=1") == id.uuidString else {
                throw LocalIssue.damaged
            }
            return try action(db)
        }
    }

    private func checkedRecords(_ db: Database) throws -> LocalRecords {
        guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok",
              try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else { throw LocalIssue.damaged }
        return try LocalRecords.read(db)
    }

    func prepare() throws {
        try protectDirectory()
        if files.fileExists(atPath: pointer.path) { return }
        guard try files.contentsOfDirectory(atPath: directory.path).isEmpty else {
            throw LocalIssue.damaged
        }
        try install(nil)
    }

    // 新建和恢复都先写独立候选库，验证前不动当前指针。交换成功才清理旧库。
    func install(_ records: LocalRecords?) throws {
        try protectDirectory()
        let old = try? activeID()
        let id = UUID()
        let candidate = file(for: id)
        do {
            if let records { _ = try records.snapshot(version: UUID()) }
            try access(id, creating: true) { db in
                if let records {
                    try records.insert(into: db)
                } else {
                    try LedgerBook(name: "本机账本", icon: "house.fill", primary: true, revision: 1).insert(db)
                }
            }
            try access(id) { db in
                let saved = try checkedRecords(db)
                _ = try saved.snapshot(version: UUID())
                if let records, saved != records { throw LocalIssue.damaged }
            }
            try checkpoint(.beforeActivation)
            try Task.checkCancellation()
            try protect(candidate)
            try Data(id.uuidString.utf8).write(to: pointer, options: [.atomic, .completeFileProtection])
        } catch {
            try? files.removeItem(at: candidate)
            throw error
        }
        // 指针替换后，即使旧文件清理失败，原目录仍受完整保护并排除系统备份。
        if let old { try? files.removeItem(at: file(for: old)) }
    }

    func records() throws -> LocalRecords {
        try protectDirectory()
        return try access(activeID()) { db in
            let records = try checkedRecords(db)
            _ = try records.snapshot(version: UUID())
            return records
        }
    }

    func execute(_ operation: LedgerOperation, previous: WorkspaceSnapshot?,
                 verify: LedgerVerification) throws -> WorkspaceSnapshot {
        do {
            try Task.checkCancellation()
            try protectDirectory()
            return try access(activeID()) { db in
                guard let text = try String.fetchOne(db, sql: "SELECT version FROM metadata"),
                      let version = UUID(uuidString: text) else { throw LocalIssue.damaged }
                if operation.reading {
                    let snapshot = try checkedRecords(db).snapshot(version: version)
                    try verify(snapshot.value)
                    return snapshot
                }

                guard let previous, previous.version == version else { throw LocalIssue.conflict }
                let change = LocalChange(db: db, workspace: previous.value, checkpoint: checkpoint)
                let changed = try change.apply(operation)
                let next = changed ? UUID() : version
                if changed {
                    try db.execute(sql: "UPDATE metadata SET version=?", arguments: [next.uuidString])
                }
                let snapshot = try LocalRecords.read(db).snapshot(version: next)
                try verify(snapshot.value)
                try checkpoint(.beforeCommit)
                return snapshot
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as LocalIssue {
            throw issue
        } catch let error as DatabaseError {
            if error.resultCode == .SQLITE_CONSTRAINT { throw LocalIssue("记录重复或仍有关联，请检查后重试。") }
            if [.SQLITE_CORRUPT, .SQLITE_NOTADB, .SQLITE_ERROR].contains(error.resultCode) {
                throw LocalIssue.damaged
            }
            throw LocalIssue.unavailable
        } catch is DecodingError {
            throw LocalIssue.damaged
        } catch is Failure {
            throw LocalIssue("账目校验未通过，请检查内容后重试。若仍无法读取，请从备份恢复。")
        } catch {
            throw LocalIssue.unavailable
        }
    }
}
