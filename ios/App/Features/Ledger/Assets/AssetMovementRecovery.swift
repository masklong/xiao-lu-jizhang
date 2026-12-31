import Foundation

// 转账、调账不能重复扣记。响应丢失时锁住本次提交的数据，直到按原标识核对。
enum AssetMovementResolution: Equatable {
    case saved
    case pending(LedgerMovement)
    case missing
    case repaymentChanged
    case collision

    var blocksEditing: Bool {
        switch self {
        case .pending, .collision: return true
        case .saved, .missing, .repaymentChanged: return false
        }
    }
}

extension Store {
    func recordMovement(_ movement: LedgerMovement) async throws -> AssetMovementResolution {
        let expected = visit
        do {
            try await write(movement)
            return .saved
        } catch let failure as Failure {
            guard session != nil, expected == visit else { throw failure }
            let conflict = failure.status == 409
            let unavailableAccount = failure.status == 404 || failure.status == 422
            guard failure.uncertainWrite || conflict || unavailableAccount else { throw failure }

            // 写入丢响应或被拒绝时主动核对一次。查不到仍沿用原标识，绝不自动重写。
            do {
                let result = try await verifyMovement(movement)
                guard result == .missing, conflict else { return result }
                // 转入余额变化已在 verifyMovement 识别，余额未变仍冲突时不能重用已撤销的标识。
                if movement.toAccountId != nil { return .collision }
                guard let previous = movement.expectedBalance,
                      assetSummary.balances[movement.accountId] != Decimal(previous) else { return .collision }
                return .missing
            } catch let check as Failure {
                guard session != nil, expected == visit else { throw check }
                return .pending(movement)
            }
        }
    }

    func verifyMovement(_ movement: LedgerMovement) async throws -> AssetMovementResolution {
        try await syncWorkspace()
        guard let saved = movements.first(where: { $0.id == movement.id }) else {
            // 转账核对转入端，调账核对原账户。先查记录，以免把已成功的还款误判为并发变化。
            if let target = movement.toAccountId, let previous = movement.expectedBalance,
               let current = assetSummary.balances[target], current != Decimal(previous) {
                return .repaymentChanged
            }
            return .missing
        }
        var expected = movement.snapshotValue
        expected.revision = saved.revision
        return expected == saved ? .saved : .collision
    }

    // 撤销丢响应时核对原记录是否仍在，绝不反向补记一笔。
    func undoMovement(_ movement: LedgerMovement) async throws {
        let expected = visit
        do {
            try await write(movement, deleting: true)
        } catch let failure as Failure {
            guard expected.session != nil, expected == visit,
                  failure.uncertainWrite || failure.status == 404 || failure.status == 409 else { throw failure }
            try await syncWorkspace()
            guard !movements.contains(where: { $0.id == movement.id }) else {
                throw Failure("这笔变动仍在，核对后可再次撤销。")
            }
        }
    }

    // 返回 false 时快照里已有同名账户或新版记录，编辑器保留输入供核对。
    func saveAccount(_ account: LedgerAccount, deleting: Bool = false) async throws -> Bool {
        let expected = visit
        do {
            try await write(account, deleting: deleting)
            return true
        } catch let failure as Failure {
            guard expected.session != nil, expected == visit,
                  failure.uncertainWrite || failure.status == 404 || failure.status == 409 || failure.status == 422
            else { throw failure }
            try await syncWorkspace()
            let current = accounts.first { $0.id == account.id }
            if deleting {
                guard current == nil else { throw Failure("账户仍在，已更新账户详情，请核对后再操作。") }
                return true
            }
            if let current, current.revision > account.revision {
                var submitted = account
                submitted.revision = current.revision
                return failure.uncertainWrite && submitted == current
            }
            if current == nil && account.revision > 0 { return false }
            if accounts.contains(where: { $0.id != account.id && $0.name == account.name }) { return false }
            throw Failure("暂未查到账户变化，请核对后再试。")
        }
    }
}
