import Foundation
import UserNotifications
import Combine

extension Session {
    // 个人账本或独立家庭使用主入口，关联家庭按成员身份分开。通知不携带凭据。
    var reminderSpace: String { link?.id ?? "home" }
}

struct TodoReminder: Equatable {
    let identifier, title, due: String
    let date: Date
    let financial: Bool

    // 给系统队列留出余量。按提前天数定位首个可能触发的日期，避免逐日扫描历史。
    static let capacity = 60

    static func upcoming(_ todos: TodoCollection, space: String, now: Date) -> [Self] {
        let calendar = Calendar(identifier: .gregorian)
        let done = todos.handled
        var candidates = [Self]()
        for plan in todos.plans where plan.state == .active {
            guard let advance = plan.spec.advance,
                  let from = calendar.date(byAdding: .day, value: advance, to: now) else { continue }
            let items = plan.pending(today: LedgerDate.key(from), handled: done, future: capacity, includePast: false)
            for item in items {
                guard let fire = item.fireDate(calendar: calendar), fire > now else { continue }
                candidates.append(Self(identifier: "todo/" + space + "/" + item.id, title: plan.spec.title,
                                       due: item.due, date: fire, financial: plan.spec.expense != nil))
            }
        }
        candidates.sort { ($0.date, $0.identifier) < ($1.date, $1.identifier) }
        return Array(candidates.prefix(capacity))
    }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = identifier.hasPrefix("todo/local/") ? "本机待办提醒" : title
        // 锁屏只展示事项和到期日，切换金额隐私设置时也不会留下旧金额。
        content.body = "到期日 " + due + "，轻点查看待办。"
        content.sound = .default
        content.userInfo = ["financial": financial]
        let fields = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: fields, repeats: false)
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }
}

// 系统队列按设备共享。串行核对，取消时等上一次添加结束，避免退出后旧提醒重新出现。
@MainActor
final class TodoReminders: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = TodoReminders()
    private let center = UNUserNotificationCenter.current()
    private var work: Task<Void, Never>?
    @Published var destination: String?
    // 授权是整台设备的设置，安排错误只展示给发起安排的那次访问。
    @Published private var notice: (visit: UUID, text: String)?

    func message(for visit: UUID) -> String? {
        notice?.visit == visit ? notice?.text : nil
    }

    @Published private(set) var denied = false

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    // iOS 18 的回调会触发 UIKit 恢复窗口。异步协议桥接可能在后台结束，显式在主线程完成。
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse,
                                             withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let id = response.notification.request.identifier
        Task { @MainActor in
            if id.hasPrefix("todo/") { self.destination = id }
            completionHandler()
        }
    }

    func authorize(for store: Store) async {
        let expected = store.visit
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            guard expected == store.visit else { return }
            notice = (expected.id, "无法申请通知权限，请在系统设置中检查。")
            return
        }
        guard expected == store.visit else { return }
        update(store.todos, space: store.reminderSpace, visit: expected.id)
    }

    // 回到个人空间即核对全部关联提醒，覆盖未再打开的家庭和旧钥匙串缺失的成员。
    @discardableResult
    func prune(_ links: [FamilyLink]) -> Task<Void, Never> {
        let previous = work
        let next = Task {
            await previous?.value
            func denied(_ request: UNNotificationRequest) -> Bool {
                let fields = request.identifier.split(separator: "/")
                guard fields.count == 4, fields[0] == "todo", fields[1] != "local", fields[1] != "home" else { return false }
                guard let link = links.first(where: { $0.id == fields[1] }) else { return true }
                guard let permissions = link.permissions else { return false }
                if !permissions.contains(.todos) { return true }
                let canPay = permissions.isSuperset(of: [.write, .assets])
                // 旧通知没有类型标志，失去财务权限时只能先清除，待进入家庭再重排。
                return !canPay && (request.content.userInfo["financial"] as? Bool) != false
            }
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            center.removePendingNotificationRequests(withIdentifiers: pending.filter(denied).map(\.identifier))
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request).filter(denied).map(\.identifier))
        }
        work = next
        return next
    }

    @discardableResult
    func update(_ todos: TodoCollection?, space: String?, visit: UUID? = nil,
                removing: Set<String> = []) -> Task<Void, Never> {
        let previous = work
        let next = Task {
            await previous?.value
            await reconcile(todos, space: space, visit: visit, removing: removing)
        }
        work = next
        return next
    }

    private func reconcile(_ todos: TodoCollection?, space: String?, visit: UUID?, removing: Set<String>) async {
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        func removed(_ id: String) -> Bool {
            guard id.hasPrefix("todo/") else { return false }
            if space == nil { return !id.hasPrefix("todo/local/") }
            return removing.contains { id.hasPrefix("todo/" + $0 + "/") }
        }
        let expired = pending.map(\.identifier).filter(removed)
        center.removePendingNotificationRequests(withIdentifiers: expired)
        center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter(removed))
        guard let space, let todos, let visit else { return }
        let settings = await center.notificationSettings()
        let allowed = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        denied = settings.authorizationStatus == .denied
        let enabled = todos.plans.contains { $0.spec.minute != nil && $0.state == .active }
        notice = !allowed && enabled ? (visit, "通知未开启，待办仍会保留在列表中。") : nil

        let prefix = "todo/" + space + "/"
        let now = Date()
        let future = allowed ? await Self.schedule(todos, space: space, now: now) : []
        let current = pending.filter { $0.identifier.hasPrefix(prefix) }
        let others = pending.filter { !$0.identifier.hasPrefix(prefix) && !removed($0.identifier) }
        let candidates = future.map(\.request) + others.filter { $0.identifier.hasPrefix("todo/") }
        let nearest = candidates.sorted {
            ($0.trigger?.nextDate ?? .distantFuture) < ($1.trigger?.nextDate ?? .distantFuture)
        }.prefix(max(0, TodoReminder.capacity - others.filter { !$0.identifier.hasPrefix("todo/") }.count))
        let ids = Set(nearest.map(\.identifier))
        let stale = pending.map(\.identifier).filter { $0.hasPrefix("todo/") && !ids.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        let done = todos.handled
        let plans = Set(todos.plans.filter { $0.state == .active }.map(\.id))
        let obsolete = delivered.map { $0.request.identifier }.filter { id in
            guard id.hasPrefix(prefix) else { return false }
            let key = String(id.dropFirst(prefix.count))
            return done.contains(key) || !plans.contains(String(key.prefix(36)))
        }
        center.removeDeliveredNotifications(withIdentifiers: obsolete)

        for request in nearest where request.identifier.hasPrefix(prefix) {
            if current.contains(where: { $0.identifier == request.identifier && $0.content.title == request.content.title
                && $0.content.userInfo["financial"] as? Bool == request.content.userInfo["financial"] as? Bool
                && $0.trigger?.nextDate == request.trigger?.nextDate }) { continue }
            do {
                try await center.add(request)
            } catch {
                notice = (visit, "部分提醒安排失败，请下拉刷新重试。")
            }
        }
    }

    @concurrent private static func schedule(_ todos: TodoCollection, space: String, now: Date) async -> [TodoReminder] {
        TodoReminder.upcoming(todos, space: space, now: now)
    }
}

private extension UNNotificationTrigger {
    var nextDate: Date? { (self as? UNCalendarNotificationTrigger)?.nextTriggerDate() }
}
