import Foundation
import GRDB

extension LocalChange {
    func todo(_ command: TodoCommand, revision: Int) throws {
        let all = workspace.todos ?? TodoCollection()
        let saved = all.plans.first { $0.id == command.id }
        if command.action == .create {
            try unused("plans", id: command.id)
            guard saved == nil, revision == 0 else { throw LocalIssue.conflict }
            let spec = try specification(command)
            try TodoPlan(id: command.id, revision: 1, spec: spec).insert(db)
            return
        }
        guard var plan = saved, plan.revision == revision, revision < Int.max else { throw LocalIssue.conflict }
        switch command.action {
        case .delete:
            try remove("plans", id: command.id)
            return
        case .edit:
            guard plan.state == .active else { throw LocalIssue.conflict }
            plan.spec = try specification(command)
        case .pause, .resume, .end:
            try changeState(&plan, command)
        case .undo, .complete, .skip, .record, .reuse:
            guard let due = command.due, TodoSpec.validDay(due),
                  plan.pending(today: due, handled: [], includePast: false).first?.due == due else {
                throw LocalIssue("该期不在计划中，请核对到期日。")
            }
            try unused("requests", id: command.request)
            try RetiredResource(resource: "requests", id: command.request).insert(db)
            let done = all.results.first { $0.id == command.occurrenceID }
            if command.action == .undo {
                guard let done, done.request == command.original else { throw LocalIssue.conflict }
                try undo(command, result: done)
            } else {
                guard done == nil else { throw LocalIssue("本期待办已处理。") }
                let retained = all.reopened?.first { $0.id == command.occurrenceID }
                try finish(command, plan: plan, due: due, retained: retained)
                return
            }
        case .create: throw LocalIssue.conflict
        }
        plan.revision += 1
        try plan.update(db)
    }

    private func specification(_ command: TodoCommand) throws -> TodoSpec {
        guard let spec = command.spec, spec.valid else { throw LocalIssue("请检查待办日期、名称和提醒时间。") }
        if let issue = spec.expense?.issue(in: workspace) { throw LocalIssue(issue) }
        return spec
    }

    private func changeState(_ plan: inout TodoPlan, _ command: TodoCommand) throws {
        let day = command.today
        guard plan.spec.unit != .once, plan.state != .ended else { throw LocalIssue.conflict }
        switch command.action {
        case .pause where plan.state == .active && day >= (plan.gaps.last?.before ?? ""):
            plan.state = .paused
            plan.cutoff = day
        case .resume where plan.state == .paused:
            guard let cutoff = plan.cutoff, day >= cutoff else { throw LocalIssue.conflict }
            if day > cutoff { plan.gaps.append(.init(after: cutoff, before: day)) }
            plan.state = .active
            plan.cutoff = nil
        case .end:
            plan.state = .ended
            plan.cutoff = plan.cutoff ?? day
        default: throw LocalIssue.conflict
        }
    }

    // 只允许删除当前期次实际关联的最新修订，禁止从命令中选择无关流水。
    private func linked(_ id: String?, _ command: TodoCommand) throws -> Entry? {
        let entry = workspace.entries.first { $0.id == id }
        guard command.entryId == entry?.id, command.entryRevision == entry?.revision else {
            throw LocalIssue("关联账目已变化，请重新核对。")
        }
        return entry
    }

    private func undo(_ command: TodoCommand, result: TodoResult) throws {
        let entry = try linked(result.entryId, command)
        if command.removeEntry == true {
            guard let entry else { throw LocalIssue.conflict }
            try write(entry, deleting: true)
        }
        try result.delete(db)
        try ReopenedTodo(planId: command.id, due: result.due, request: command.request,
                         entryId: command.removeEntry == true ? nil : entry?.id).insert(db)
    }

    private func finish(_ command: TodoCommand, plan: TodoPlan, due: String, retained: ReopenedTodo?) throws {
        let entry = try linked(retained?.entryId, command)
        guard (entry != nil) == (command.action == .reuse),
              command.action == .record || command.expense == nil else { throw LocalIssue.conflict }
        var entryID = entry?.id
        if command.action == .record {
            guard plan.spec.expense != nil, let expense = command.expense, expense.valid,
                  expense.issue(in: workspace) == nil, let amount = expense.amount,
                  let date = command.date, TodoSpec.validDay(date) else { throw LocalIssue("请核对实付金额和关联信息。") }
            let note = command.note?.trimmed ?? ""
            let item = Entry(id: UUID().uuidString.lowercased(), amount: amount, kind: "expense",
                             category: expense.category, date: date, note: note.isEmpty ? plan.spec.title : note,
                             bookId: expense.bookId, accountId: expense.accountId)
            try write(item)
            try checkpoint(.payment)
            entryID = item.id
        }
        if let retained { try retained.delete(db) }
        let action = command.action == .reuse ? "record" : command.action.rawValue
        guard let result = TodoResult.Action(rawValue: action) else { throw LocalIssue.conflict }
        try TodoResult(planId: plan.id, due: due, title: plan.spec.title, author: "我", request: command.request,
                       action: result, finishedAt: Int(Date().timeIntervalSince1970), entryId: entryID).insert(db)
    }
}
