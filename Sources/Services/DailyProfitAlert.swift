import Foundation
import UserNotifications

/// 每日涨跌本地通知（与限额通知分开开关，不养服务器）。
///
/// 逻辑（fixture 镜像验证 scripts/stage4-fixture.py）：
/// - 每晚约 21:40 发；打开 App/后台刷新（21:35 BG）时重新排程，
///   21:30 后刷新到新净值直接补发，不等排程。
/// - 去重：按各只净值日组合键，同一批净值只发一次；新净值出
///   （哪怕只有 QDII 晚到）键变了才再发。
/// - 过期不发旧数：最新净值日距今超过 4 天（长假后数据没更新）
///   直接跳过，不拿旧涨跌冒充今日；4 天内（周末+QDII 滞后）
///   照发但文案标清净值日与覆盖只数。
/// - iOS 后台/排程不保证准时，文案不承诺；金额可隐藏（锁屏隐私）。
@MainActor
enum DailyProfitAlert {
    static let identifierPrefix = "daily-profit-"
    static let staleDays = 4

    /// 纯决策：send=立刻发 / schedule=排今晚 21:40 / skip=不发。
    /// 抽成纯函数供 fixture 镜像逐例验证。
    enum Decision: Equatable { case send, schedule, skip(String) }
    static func decide(enabled: Bool, key: String?, lastKey: String?,
                       maxNavDate: String?, today: String,
                       hour: Int, minute: Int) -> Decision {
        guard enabled else { return .skip("开关关") }
        guard let key, let maxNavDate else { return .skip("无净值数据") }
        if key == lastKey { return .skip("同一批净值已发") }
        if daysBetween(maxNavDate, today) > staleDays {
            return .skip("净值过期")
        }
        // 21:30 后已有新净值：直接发；之前排 21:40 触发
        if hour > 21 || (hour == 21 && minute >= 30) { return .send }
        return .schedule
    }
    static func daysBetween(_ from: String, _ to: String) -> Int {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        guard let a = f.date(from: from), let b = f.date(from: to) else { return 999 }
        return Calendar.current.dateComponents([.day], from: a, to: b).day ?? 999
    }

    static func body(summary: AppStore.DailyProfitSummary, hideAmount: Bool) -> String {
        let navLabel = summary.minNavDate == summary.maxNavDate
            ? "净值 \(String(summary.maxNavDate.suffix(5)))"
            : "净值 \(String(summary.minNavDate.suffix(5)))~\(String(summary.maxNavDate.suffix(5)))"
        let cover = "覆盖 \(summary.covered)/\(summary.holdingsCount) 只"
        if hideAmount {
            let dir = summary.gain > 0 ? "涨了" : summary.gain < 0 ? "跌了" : "没涨没跌"
            return "今日\(dir)（金额已隐藏）· \(cover) · \(navLabel)"
        }
        return "今日 \(Fmt.smoney(summary.gain)) · 总金额 \(Fmt.money(summary.total))"
            + " · \(cover) · \(navLabel)"
    }

    static func refresh(store: AppStore) {
        let center = UNUserNotificationCenter.current()
        // 先清旧排程（净值键变了旧文案作废），再按决策重排/补发
        center.getPendingNotificationRequests { requests in
            let old = requests.map(\.identifier)
                .filter { $0.hasPrefix(identifierPrefix) }
            if !old.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: old)
            }
        }
        guard store.user.dailyProfitAlertsEnabled else { return }
        let summary = store.dailyProfitSummary
        let now = Date()
        let cal = Calendar.current
        let decision = decide(
            enabled: true, key: summary?.key,
            lastKey: store.user.lastDailyProfitKey,
            maxNavDate: summary?.maxNavDate,
            today: AppStore.dayString(now),
            hour: cal.component(.hour, from: now),
            minute: cal.component(.minute, from: now))
        guard let summary else { return }
        let content = UNMutableNotificationContent()
        content.title = "每日涨跌"
        content.body = body(summary: summary,
                            hideAmount: store.user.dailyProfitHideAmount)
        content.sound = .default
        switch decision {
        case .send:
            let req = UNNotificationRequest(
                identifier: identifierPrefix + summary.key,
                content: content, trigger: nil)
            center.add(req)
            store.user.lastDailyProfitKey = summary.key
            store.saveUser()
        case .schedule:
            var comps = cal.dateComponents([.year, .month, .day], from: now)
            comps.hour = 21; comps.minute = 40
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(
                identifier: identifierPrefix + summary.key,
                content: content, trigger: trigger)
            center.add(req)
            // 排程不算已发：净值再更新时键变了会重排；真发了下次打开
            // 若键未变且已过 21:30 会补发一条——为防重复，排程时也记键，
            // 代价是用户关通知权限时这一批不再补（可接受，不刷屏优先）
            store.user.lastDailyProfitKey = summary.key
            store.saveUser()
        case .skip:
            break
        }
    }

    static func cancelAll() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier)
                .filter { $0.hasPrefix(identifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
}
