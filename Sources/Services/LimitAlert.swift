import Foundation
import BackgroundTasks
import UserNotifications

/// 限额变化本地推送：后台约在数据更新后（09:35 / 21:35）刷新 limits.json，
/// 与上次记录的持仓基金实际限额对比，变了发一条本地通知汇总。
/// iOS 后台调度不保证准时，系统决定实际运行时间；前台打开 App 时也会对比。
enum LimitAlert {
    static let taskID = "com.adh1cu.nasdaq-dca.limit-refresh"

    /// 安排下一次后台刷新（对齐数据更新 09:30 / 21:30，留 5 分钟余量）
    static func scheduleNext() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = nextCheckDate()
        try? BGTaskScheduler.shared.submit(request)
    }
    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
    }
    private static func nextCheckDate() -> Date {
        let cal = Calendar.current
        let now = Date()
        let candidates = [(9, 35), (21, 35)].compactMap { hour, minute in
            cal.nextDate(after: now,
                         matching: DateComponents(hour: hour, minute: minute),
                         matchingPolicy: .nextTime)
        }
        return candidates.min() ?? now.addingTimeInterval(6 * 3600)
    }

    static func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }
    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func notify(title: String, body: String, identifier: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// 设置里的测试通知：点击后排 3 秒触发。本地通知由系统排程，
    /// 退出 App、划掉后台都不影响到点推送。返回 false = 系统通知没开/排程失败。
    /// 固定 identifier：连点只保留最后一次，不会连环弹。
    static func scheduleTestNotification() async -> Bool {
        await requestAuthorizationIfNeeded()
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional || status == .ephemeral else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = "测试通知"
        content.body = "推送通了，划掉后台也能收到。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)
        let request = UNNotificationRequest(identifier: "test-notification",
                                            content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }
}

/// 前台也弹横幅（不然打开 App 时限额变了反而看不到通知）
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

/// 上次记录的单只基金限额状态（实际扣款上限口径，含支付宝特例）
struct LimitState: Codable, Equatable {
    var status: String
    var cap: Double?       // nil = 不扣款（暂停）；unlimited 时 cap 无意义
    var unlimited: Bool

    var display: String {
        if unlimited { return "不限额" }
        guard let cap else { return "暂停申购" }
        return Fmt.daily(cap) + "/日"
    }
}
