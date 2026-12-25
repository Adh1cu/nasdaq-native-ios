import SwiftUI

/// 今日投入：只查看（右上角设置齿轮除外）。实际扣款为主，计划弱化对照。
struct InvestView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        let rows = store.user.holdings.sorted { a, b in
            store.deduct(a) != store.deduct(b) ? store.deduct(a) > store.deduct(b)
                : (a.plan != b.plan ? a.plan > b.plan : a.code < b.code)
        }
        NavigationStack {
            PageScroll {
                GlassCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(Fmt.daily(store.todayDueTotal))
                                .font(theme.displayFont(size: 42))
                                .monospacedDigit()
                            Text("/日").foregroundStyle(theme.muted)
                        }
                        Text("折算日均 \(Fmt.daily(store.plannedDailyAverage))/日 · 每期共 \(Fmt.daily(store.perPeriodTotal))")
                            .foregroundStyle(theme.muted).monospacedDigit()
                    }
                }
                if rows.isEmpty {
                    GlassCard { Text("暂无投入数据。").foregroundStyle(theme.muted) }
                } else {
                    GlassCard {
                        VStack(spacing: 4) {
                            ForEach(Array(rows.enumerated()), id: \.element.code) { i, h in
                                row(h)
                                if i < rows.count - 1 { ThemeDivider() }
                            }
                        }
                    }
                    Text(conclusion)
                        .font(.subheadline).foregroundStyle(theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .navigationTitle("投入")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { SettingsGearButton() } }
        }
    }

    private var conclusion: String {
        var parts = ["今日应扣 \(Fmt.daily(store.todayDueTotal))",
                     "折算日均 \(Fmt.daily(store.plannedDailyAverage))"]
        if store.limitGap > 0 { parts.append("因限额未投 \(Fmt.daily(store.limitGap))") }
        if store.blockedGap > 0 { parts.append("因暂停未投 \(Fmt.daily(store.blockedGap))") }
        if !store.missingPlan.isEmpty { parts.append("\(store.missingPlan.count) 只计划没截到") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func row(_ h: Holding) -> some View {
        let f = store.fund(h.code)
        let today = store.todayDeduct(h) ?? 0
        let planMissing = h.plan <= 0 && h.planState == "unknown" && f.status == "open"
        let over = f.cap != nil && f.cap!.isFinite && h.plan > 0 && f.cap! < h.plan
        let blocked = f.status != "open" && f.cap == nil
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(f.name)
                if over {
                    Tag(text: "限 \(Fmt.daily(f.cap!))/日 · 投不满，实际到账 \(Fmt.daily(today))", color: theme.red)
                } else if f.status == "failed" {
                    Tag(text: "扣款失败 · 实际到账 ¥0", color: theme.red)
                } else if blocked {
                    Tag(text: "暂停申购 · 实际到账 ¥0", color: theme.red)
                } else if f.status != "open", let cap = f.cap {
                    Tag(text: "支付宝限 \(Fmt.daily(cap))/日 · 实际到账 \(Fmt.daily(today))", color: theme.amberText)
                }
                if !h.note.isEmpty {
                    Text(h.note).font(.caption.weight(.semibold)).foregroundStyle(theme.red)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if planMissing {
                    Text("没截到").foregroundStyle(theme.amberText)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text(Fmt.daily(today)).font(.headline).monospacedDigit()
                            .foregroundStyle(today == 0 && h.plan > 0 ? theme.muted : theme.text)
                        Text("/日").font(.caption).foregroundStyle(theme.muted)
                    }
                }
                if planMissing || today != h.plan {
                    Text(planMissing ? "计划 没截到" : "计划 \(Fmt.daily(h.plan))/日")
                        .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                }
            }
        }
        .padding(.vertical, 8)
    }
}
