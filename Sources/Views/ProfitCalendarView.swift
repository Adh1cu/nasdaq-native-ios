import SwiftUI

/// 收益日历（支付宝式）：月历格子带当日金额、红涨绿跌（随设置口径），
/// 点哪天下面出当日各只明细。数据 = 份额 × 历史净值涨跌（AppStore.dailyProfits），
/// 用户不用录入；没净值的日子（周末/假期）灰显 0.00，今天未更新标「未更新」。
struct ProfitCalendarView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var monthOffset = 0          // 0=本月，-1=上月…
    @State private var selectedDate: String?

    private var profits: [String: AppStore.DayProfit] {
        Dictionary(uniqueKeysWithValues: store.dailyProfits.map { ($0.date, $0) })
    }
    private var monthAnchor: Date {
        Calendar.current.date(byAdding: .month, value: monthOffset,
                              to: Calendar.current.startOfDay(for: Date())) ?? Date()
    }
    private var monthTitle: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年 M月"
        return f.string(from: monthAnchor)
    }
    private var monthTotal: Double {
        let prefix = String(key(monthAnchor).prefix(7))
        return store.dailyProfits.filter { $0.date.hasPrefix(prefix) }
            .reduce(0) { $0 + $1.total }
    }
    private func key(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    var body: some View {
        let pal = palette(store, theme)
        NavigationStack {
            PageScroll {
                GlassCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("收益日历").font(.headline)
                            Spacer()
                            Text("本月 \(Fmt.smoney(monthTotal))")
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(pal.trend(monthTotal))
                        }
                        HStack {
                            Button { monthOffset -= 1 } label: {
                                Image(systemName: "chevron.left")
                            }
                            Spacer()
                            Text(monthTitle).font(.headline).monospacedDigit()
                            Spacer()
                            Button { monthOffset += 1 } label: {
                                Image(systemName: "chevron.right")
                            }
                            .disabled(monthOffset >= 0)
                            .opacity(monthOffset >= 0 ? 0.3 : 1)
                        }
                        .foregroundStyle(theme.accent)
                        weekdayHeader
                        calendarGrid(pal)
                        if store.dailyProfits.isEmpty {
                            Text("历史净值更新中，下次数据刷新后显示。")
                                .font(.subheadline).foregroundStyle(theme.muted)
                        }
                    }
                }
                if let date = selectedDate, let day = profits[date] {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("当日收益明细").font(.headline)
                                Text("(\(date.replacingOccurrences(of: "-", with: ".")))")
                                    .font(.subheadline).foregroundStyle(theme.muted)
                                    .monospacedDigit()
                                Spacer()
                                Text(Fmt.smoney(day.total))
                                    .font(.headline).monospacedDigit()
                                    .foregroundStyle(pal.trend(day.total))
                            }
                            .padding(.bottom, 6)
                            ForEach(Array(day.byFund.enumerated()), id: \.element.code) { i, r in
                                HStack {
                                    Text(store.fund(r.code).name)
                                    Spacer()
                                    Text(Fmt.smoney(r.profit)).monospacedDigit()
                                        .foregroundStyle(pal.trend(r.profit))
                                }
                                .padding(.vertical, 7)
                                if i < day.byFund.count - 1 { ThemeDivider() }
                            }
                        }
                    }
                }
                Text("按份额 × 当日净值涨跌估算，QDII 净值滞后 1–2 天，以支付宝为准。")
                    .font(.caption).foregroundStyle(theme.muted)
            }
            .navigationTitle("收益日历")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if selectedDate == nil { selectedDate = store.yesterdayProfit?.date }
            }
        }
        .environment(\.theme, theme)
    }

    private var weekdayHeader: some View {
        HStack(spacing: 4) {
            ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) { d in
                Text(d).font(.caption).foregroundStyle(theme.muted)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func calendarGrid(_ pal: Palette) -> some View {
        let cal = Calendar.current
        let first = cal.date(from: cal.dateComponents([.year, .month], from: monthAnchor))!
        let daysInMonth = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = cal.component(.weekday, from: first) - 1   // 周日开头
        let cells = lead + daysInMonth
        let rows = (cells + 6) / 7
        VStack(spacing: 4) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { col in
                        let idx = row * 7 + col - lead
                        if idx >= 0 && idx < daysInMonth {
                            dayCell(day: idx + 1, first: first, pal: pal)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, minHeight: 52)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dayCell(day: Int, first: Date, pal: Palette) -> some View {
        let cal = Calendar.current
        let date = cal.date(byAdding: .day, value: day - 1, to: first)!
        let dateKey = key(date)
        let profit = profits[dateKey]?.total
        let isToday = cal.isDateInToday(date)
        let isFuture = date > cal.startOfDay(for: Date())
        let selected = selectedDate == dateKey
        Button {
            if profit != nil { selectedDate = dateKey }
        } label: {
            VStack(spacing: 2) {
                Text(isToday ? "今" : "\(day)")
                    .font(.subheadline.weight(selected ? .bold : .regular))
                    .monospacedDigit()
                if let profit {
                    Text((profit > 0 ? "+" : profit < 0 ? "-" : "") + Fmt.num(abs(profit)))
                        .font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(selected ? theme.onAccent : pal.trend(profit))
                        .lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    Text(isToday ? "未更新" : isFuture ? "" : "0.00")
                        .font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(theme.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(cellBg(profit: profit, selected: selected, pal: pal),
                        in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(selected ? theme.onAccent : theme.text)
        }
        .buttonStyle(.plain)
        .disabled(profit == nil)
    }

    private func cellBg(profit: Double?, selected: Bool, pal: Palette) -> Color {
        if selected { return pal.trend(profit ?? 0) }
        guard let profit else { return theme.fill.opacity(0.5) }
        return pal.trend(profit).opacity(0.13)
    }
}
