import SwiftUI
import WidgetKit
import ActivityKit

@main
struct NasdaqWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        ImportGuideLiveActivity()
    }
}

// MARK: - 今日投入小组件

struct TodayEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot?   // App Group 快照；签名丢 entitlement 时为 nil
    var marketCapacity: Double?     // 降级：全市场可申购限额合计（自己拉 limits.json）
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry {
        TodayEntry(date: Date(),
                   snapshot: WidgetSnapshot(actualPerDay: 51, plannedPerDay: 110,
                                            limitGap: 59, totalAmount: 8792,
                                            totalProfit: -527, holdingsCount: 9,
                                            updatedAt: ""),
                   marketCapacity: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        completion(TodayEntry(date: Date(), snapshot: SharedStore.readSnapshot(),
                              marketCapacity: nil))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        Task {
            let snapshot = SharedStore.readSnapshot()
            let capacity = snapshot == nil ? await Self.fetchMarketCapacity() : nil
            let entry = TodayEntry(date: Date(), snapshot: snapshot, marketCapacity: capacity)
            // App 写快照时会主动 reload；这里兜底 6 小时刷一次
            let next = Date().addingTimeInterval(6 * 3600)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }
    /// 降级数据：拉线上 limits.json，合计 open 基金单日限额
    private static func fetchMarketCapacity() async -> Double? {
        guard let url = URL(string: "https://adh1cu.github.io/nasdaq/limits.json"),
              let data = try? await URLSession.shared.data(from: url).0,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let funds = obj["funds"] as? [String: Any] else { return nil }
        var total = 0.0
        for (_, value) in funds {
            guard let fund = value as? [String: Any],
                  fund["status"] as? String == "open",
                  let limit = fund["limit"] as? Double else { continue }
            total += limit
        }
        return total > 0 ? total : nil
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NasdaqTodayWidget", provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("今日投入")
        .description("一眼看今天实际投多少、因限额少投多少。")
        .supportedFamilies([.systemSmall, .systemMedium,
                            .accessoryRectangular, .accessoryCircular])
    }
}

struct TodayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: TodayEntry

    var body: some View {
        if let s = entry.snapshot {
            switch family {
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Text("今日").font(.caption2)
                    Text(dailyText(s.actualPerDay)).font(.headline).monospacedDigit()
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text("今日投入 \(dailyText(s.actualPerDay))/日")
                        .font(.headline).monospacedDigit()
                    Text("折算日均 \(dailyText(s.plannedPerDay)) · 因限额未投 \(dailyText(s.limitGap))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            case .systemMedium:
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("今日投入").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("总金额 \(moneyText(s.totalAmount))")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(dailyText(s.actualPerDay) + "/日")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("折算日均 \(dailyText(s.plannedPerDay)) · 因限额未投 \(dailyText(s.limitGap)) · 收益 \(signedMoneyText(s.totalProfit))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Text("今日投入").font(.caption).foregroundStyle(.secondary)
                    Text(dailyText(s.actualPerDay) + "/日")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("折算日均 \(dailyText(s.plannedPerDay))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if s.limitGap > 0 {
                        Text("因限额未投 \(dailyText(s.limitGap))")
                            .font(.caption).foregroundStyle(.orange).monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            // 没拿到 App 快照（多半是签名没保留 App Group）：显示全市场容量
            VStack(alignment: .leading, spacing: 4) {
                Text("纳指限额").font(.caption).foregroundStyle(.secondary)
                if let capacity = entry.marketCapacity {
                    Text(dailyText(capacity) + "/日")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("全市场可申购合计").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("打开纳指管家同步").font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dailyText(_ n: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal; f.maximumFractionDigits = 2
        f.locale = Locale(identifier: "zh_CN")
        return "¥" + (f.string(from: NSNumber(value: n)) ?? "\(n)")
    }
    private func moneyText(_ n: Double) -> String { "¥" + String(format: "%.2f", n) }
    private func signedMoneyText(_ n: Double) -> String {
        (n > 0 ? "+¥" : n < 0 ? "-¥" : "¥") + String(format: "%.2f", abs(n))
    }
}

// MARK: - 灵动岛导入引导

struct ImportGuideLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ImportGuideAttributes.self) { context in
            // 锁屏 / 横幅
            HStack(spacing: 12) {
                Image(systemName: "record.circle")
                    .font(.title2).foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline)
                    Text(context.state.instruction)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2)
                    ProgressView(value: context.state.progress)
                        .tint(.red)
                }
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "record.circle")
                        .font(.title2).foregroundStyle(.red)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.title).font(.headline)
                        Text(context.state.instruction)
                            .font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).lineLimit(3)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressView(value: context.state.progress).tint(.red)
                }
            } compactLeading: {
                Image(systemName: "record.circle").foregroundStyle(.red)
            } compactTrailing: {
                Text("\(Int(context.state.progress * 100))%")
                    .font(.caption).monospacedDigit()
            } minimal: {
                Image(systemName: "record.circle").foregroundStyle(.red)
            }
        }
    }
}
