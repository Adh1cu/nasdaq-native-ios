import Foundation
import ActivityKit

/// App 与小组件扩展共享（两个 target 都编译 Sources/Shared）。
/// 数据经 App Group 容器传递；自签若丢掉 App Group entitlement，
/// 容器为 nil，小组件自动降级为只显示全市场限额，不崩。
enum SharedStore {
    static let appGroupID = "group.com.adh1cu.nasdaq-dca"
    private static var snapshotURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("widget-snapshot.json")
    }
    static func writeSnapshot(_ snapshot: WidgetSnapshot) {
        guard let url = snapshotURL,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }
    static func readSnapshot() -> WidgetSnapshot? {
        guard let url = snapshotURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }
}

/// 小组件要看的数：今日实际/计划投入、总金额、收益。App 每次存数据时刷新。
struct WidgetSnapshot: Codable {
    var actualPerDay: Double    // 今日应扣（旧字段名保留，兼容已存快照解码）
    var plannedPerDay: Double   // 折算日均
    var perPeriodTotal: Double? // 每期合计，新字段可选，旧快照没有也能解
    var unknownCycleCount: Int?
    var limitGap: Double
    var totalAmount: Double
    var totalProfit: Double
    var holdingsCount: Int
    var updatedAt: String
}

/// 灵动岛导入引导：录屏时切到支付宝，岛上一直挂着下一步该滑什么。
struct ImportGuideAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String        // 如「录屏滑持仓」
        var instruction: String  // 如「支付宝 基金→持有，从上滑到底，别截断」
        var progress: Double     // 0...1
    }
    var modeName: String         // 导入数据 / 校准持仓
}
