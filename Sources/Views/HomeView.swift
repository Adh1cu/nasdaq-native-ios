import SwiftUI
import Charts

struct HomeView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var showImport = false
    @State private var showFearGreed = false
    @State private var pendingText = ""
    @State private var showCalendar = false
    @FocusState private var pendingFocused: Bool

    var body: some View {
        let pal = palette(store, theme)
        NavigationStack {
            PageScroll {
                totalCard(pal)
                if store.user.holdings.isEmpty {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("还没有数据，先导入数据。").font(.headline)
                            Button { showImport = true } label: {
                                Label("导入数据", systemImage: "square.and.arrow.down")
                            }
                            .buttonStyle(AccentButtonStyle(theme: theme))
                        }
                    }
                } else {
                    pendingSnapshotCard
                }
                chartCard(pal)
                if let fg = store.limits?.fearGreed {
                    fearGreedCard(fg, pal)
                        .onTapGesture { showFearGreed = true }
                }
                if let updated = store.limits?.updatedAt {
                    Text("限额数据更新 \(updated.replacingOccurrences(of: "T", with: " ").prefix(16)) · 以基金公司公告与支付宝显示为准")
                        .font(.caption).foregroundStyle(theme.muted)
                }
                if let err = store.loadError {
                    Text(err).font(.caption).foregroundStyle(theme.red)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            // 点空白收键盘：聚焦时透明层接管点击，先收键盘再操作页面
            .overlay {
                if pendingFocused {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { commitPending(); pendingFocused = false }
                }
            }
            .navigationTitle("主页")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { SettingsGearButton() } }
            .sheet(isPresented: $showImport) {
                NavigationStack { ImportView(mode: .full) }
            }
            .sheet(isPresented: $showCalendar) { ProfitCalendarView() }
            .sheet(isPresented: $showFearGreed) {
                if let fg = store.limits?.fearGreed {
                    FearGreedDetailView(fg: fg)
                }
            }
            .onAppear {
                pendingText = store.user.pending > 0 ? Fmt.num(store.user.pending) : ""
            }
        }
    }

    private func totalCard(_ pal: Palette) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(Fmt.money(store.totalAmount))
                    .font(theme.displayFont(size: 46))
                    .monospacedDigit()
                HStack(spacing: 16) {
                    Text(Fmt.smoney(store.totalProfit))
                        .font(.headline).monospacedDigit()
                        .foregroundStyle(pal.trend(store.totalProfit))
                    if let note = store.navNote {
                        Text(note).font(.caption).foregroundStyle(theme.muted)
                    }
                }
                if !store.user.holdings.isEmpty {
                    Button { showCalendar = true } label: {
                        HStack(spacing: 8) {
                            Text("昨日收益").foregroundStyle(theme.muted)
                            if let y = store.yesterdayProfit {
                                Text(Fmt.smoney(y.total))
                                    .font(.headline).monospacedDigit()
                                    .foregroundStyle(pal.trend(y.total))
                                Text(String(y.date.suffix(5)))
                                    .font(.caption).foregroundStyle(theme.muted)
                                    .monospacedDigit()
                            } else {
                                Text("更新中").foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Text("收益日历").font(.subheadline)
                                .foregroundStyle(theme.accent)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ThemeDivider().padding(.vertical, 4)
                HStack {
                    Text("买入待确认").foregroundStyle(theme.muted)
                    Spacer()
                    Text("¥").foregroundStyle(theme.muted)
                    TextField("0.00", text: $pendingText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 110).monospacedDigit()
                        .focused($pendingFocused)
                        .onSubmit { commitPending(); pendingFocused = false }
                        .onChange(of: pendingText) { _, _ in commitPending() }
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("完成") {
                                    commitPending()
                                    pendingFocused = false
                                }
                            }
                        }
                }
                .font(.body)
            }
        }
    }

    private func commitPending() {
        let v = Double(pendingText.replacingOccurrences(of: ",", with: "")) ?? 0
        if v != store.user.pending {
            store.setPending(v)
            store.saveUser()
        }
    }

    /// 待确认快照：金额任何值都可能合法（扣款/确认逐只进行、时点随机），
    /// 只展示金额+录入时间，过期标注可能已变，不做整数倍对账、不标红催重截。
    private var pendingSnapshotCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                if !store.missingPlan.isEmpty {
                    Label("\(store.missingPlan.count) 只计划没截全。补截计划页，已暂停的计划也要截。",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.amberText)
                }
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(theme.muted)
                    Text(pendingSnapshotText)
                        .foregroundStyle(theme.muted)
                }
            }
            .font(.subheadline)
        }
    }

    private var pendingSnapshotText: String {
        let pending = store.user.pending
        guard let stamp = store.user.pendingUpdatedAt,
              let date = ISO8601DateFormatter().date(from: stamp) else {
            return pending > 0
                ? "待确认 \(Fmt.money(pending))（录入时间未知，可能已变）"
                : "待确认 ¥0.00"
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月d日 HH:mm"
        let when = fmt.string(from: date)
        // 过了下一个扣款/确认窗口（约一天）就可能已变，只标注不报警
        let stale = Date().timeIntervalSince(date) > 24 * 3600
        return stale
            ? "待确认 \(Fmt.money(pending)) · \(when) 录入，可能已变"
            : "待确认 \(Fmt.money(pending)) · \(when) 录入"
    }

    private func chartCard(_ pal: Palette) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Picker("走势", selection: Binding(
                    get: { store.user.chartMode },
                    set: { store.user.chartMode = $0; store.saveUser() })) {
                    Text("我的组合").tag("portfolio")
                    Text("纳指100·200日线").tag("ndx")
                }
                .pickerStyle(.segmented)

                if store.user.chartMode == "ndx" {
                    ndxChart(pal)
                } else {
                    portfolioChart(pal)
                }
            }
        }
    }

    @ViewBuilder
    private func portfolioChart(_ pal: Palette) -> some View {
        let pts = store.user.snapshots
        if store.user.holdings.isEmpty {
            chartEmpty("导入后显示走势")
        } else if pts.count < 2 {
            chartEmpty("数据积累中，明天起显示走势")
        } else {
            let diff = (pts.last?.total ?? 0) - (pts.first?.total ?? 0)
            HStack {
                Text("\(String(pts.last!.d.suffix(5))) · \(Fmt.money(pts.last!.total))")
                    .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                Spacer()
                Text(Fmt.smoney(diff)).font(.subheadline.weight(.semibold))
                    .foregroundStyle(pal.trend(diff)).monospacedDigit()
            }
            Chart(pts) { p in
                LineMark(x: .value("日期", p.d), y: .value("总金额", p.total))
                    .foregroundStyle(pal.trend(diff))
                    .interpolationMethod(.catmullRom)
                AreaMark(x: .value("日期", p.d), y: .value("总金额", p.total))
                    .foregroundStyle(pal.trend(diff).opacity(0.10))
                    .interpolationMethod(.catmullRom)
            }
            .chartXAxis(.hidden)
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 150)
        }
    }

    @ViewBuilder
    private func ndxChart(_ pal: Palette) -> some View {
        if let ndx = store.limits?.ndx, let series = ndx.series, series.count >= 2 {
            let pts = series.filter { $0.ma200 != nil }
            let diff = (pts.last?.close ?? 0) - (pts.first?.close ?? 0)
            HStack {
                Text("\(String(ndx.date.suffix(5))) · \(Fmt.num(ndx.close)) · 200日线 \(Fmt.num(ndx.ma200))")
                    .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                Spacer()
                Text(String(format: "%+0.2f%%", ndx.deviationPct))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(pal.trend(ndx.deviationPct)).monospacedDigit()
            }
            Chart {
                ForEach(pts) { p in
                    LineMark(x: .value("日期", p.date), y: .value("纳指100", p.close),
                             series: .value("线", "close"))
                        .foregroundStyle(pal.trend(diff))
                }
                ForEach(pts) { p in
                    LineMark(x: .value("日期", p.date), y: .value("200日均线", p.ma200 ?? 0),
                             series: .value("线", "ma"))
                        .foregroundStyle(theme.amber)
                        .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [5, 4]))
                }
            }
            .chartXAxis(.hidden)
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 150)
            HStack(spacing: 14) {
                legendDot(pal.trend(diff), "纳指100")
                legendDot(theme.amber, "200日均线")
            }
            if ndx.crossed == "up" {
                Text("纳指100 刺破200日均线（\(String(ndx.date.suffix(5)))）· 收盘 \(Fmt.num(ndx.close))，均线 \(Fmt.num(ndx.ma200))。按你的策略，可考虑加仓。")
                    .font(.subheadline).foregroundStyle(pal.up)
            } else if ndx.crossed == "down" {
                Text("纳指100 跌破200日均线（\(String(ndx.date.suffix(5)))）· 收盘 \(Fmt.num(ndx.close))，均线 \(Fmt.num(ndx.ma200))。")
                    .font(.subheadline).foregroundStyle(pal.down)
            }
        } else {
            chartEmpty("指数数据更新中")
        }
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption).foregroundStyle(theme.muted)
        }
    }

    private func chartEmpty(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(theme.muted)
            .frame(maxWidth: .infinity, minHeight: 110)
    }

    private func fearGreedCard(_ fg: FearGreed, _ pal: Palette) -> some View {
        GlassCard {
            HStack(spacing: 18) {
                FearGreedGauge(score: fg.score, intl: store.user.upDownIntl, dark: theme.isDark, ink: theme.text)
                    .frame(width: 130, height: 94)
                VStack(alignment: .leading, spacing: 4) {
                    Text("恐贪指数").font(.headline)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(Int(fg.score.rounded()))")
                            .font(theme.displayFont(size: 30))
                            .monospacedDigit()
                        Text(fg.label).foregroundStyle(theme.muted)
                    }
                    Text(fgSub(fg)).font(.caption).foregroundStyle(theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private func fgSub(_ fg: FearGreed) -> String {
        var parts: [String] = []
        if let ts = fg.timestamp, ts.count >= 10 { parts.append("更新 \(ts.dropFirst(5).prefix(5))") }
        if let p = fg.previousClose { parts.append("昨日 \(Int(p.rounded()))") }
        if let p = fg.previous1Week { parts.append("一周前 \(Int(p.rounded()))") }
        return parts.joined(separator: " · ")
    }
}

/// 半圆仪表：5 段色弧 + 指针，颜色克制（对齐网页版）
struct FearGreedGauge: View {
    var score: Double
    var intl: Bool
    var dark: Bool
    var ink: Color
    var body: some View {
        VStack(spacing: 0) {
        Canvas { ctx, size in
            var cols: [Color] = dark
                ? [Color(red: 0.50, green: 0.72, blue: 0.59), Color(red: 0.66, green: 0.78, blue: 0.61),
                   Color(red: 0.85, green: 0.79, blue: 0.56), Color(red: 0.85, green: 0.68, blue: 0.49),
                   Color(red: 0.85, green: 0.56, blue: 0.53)]
                : [Color(red: 0.14, green: 0.54, blue: 0.24), Color(red: 0.48, green: 0.78, blue: 0.31),
                   Color(red: 1, green: 0.80, blue: 0), Color(red: 1, green: 0.58, blue: 0),
                   Color(red: 1, green: 0.23, blue: 0.19)]
            if intl { cols.reverse() }
            let segs: [(Double, Double)] = [(0, 25), (25, 45), (45, 55), (55, 75), (75, 100)]
            let cx = size.width / 2, cy = size.height - 6
            let r = min(size.width / 2, size.height) - 8
            for (i, seg) in segs.enumerated() {
                var path = Path()
                path.addArc(center: CGPoint(x: cx, y: cy), radius: r,
                            startAngle: .degrees(180 - seg.0 * 1.8),
                            endAngle: .degrees(180 - seg.1 * 1.8),
                            clockwise: false)
                ctx.stroke(path, with: .color(cols[i].opacity(0.85)),
                           style: StrokeStyle(lineWidth: 11))
            }
            let v = min(max(score, 0), 100)
            let ang = Double.pi * (1 - v / 100)
            let tip = CGPoint(x: cx + (r - 16) * cos(ang), y: cy - (r - 16) * sin(ang))
            var needle = Path()
            needle.move(to: CGPoint(x: cx, y: cy)); needle.addLine(to: tip)
            ctx.stroke(needle, with: .color(ink),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: cx - 4.5, y: cy - 4.5, width: 9, height: 9)),
                     with: .color(ink))
        }
        HStack {
            Text("恐").font(.caption.weight(.semibold))
            Spacer()
            Text("贪").font(.caption.weight(.semibold))
        }
        .foregroundStyle(ink.opacity(0.75))
        .padding(.horizontal, 2)
        }
    }
}

/// 恐贪详情：点卡片打开。历史走势（1月/3月/1年）+ 7 个分项分数条。
/// 数据来自 limits.json fear_greed.history / components（CNN graphdata），
/// 旧数据没有这两项时如实提示等下次数据更新，不编造。
struct FearGreedDetailView: View {
    var fg: FearGreed
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var rangeDays = 90

    var body: some View {
        let pal = palette(store, theme)
        NavigationStack {
            PageScroll {
                GlassCard {
                    HStack(spacing: 18) {
                        FearGreedGauge(score: fg.score, intl: store.user.upDownIntl,
                                       dark: theme.isDark, ink: theme.text)
                            .frame(width: 130, height: 94)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(Int(fg.score.rounded()))")
                                .font(theme.displayFont(size: 36)).monospacedDigit()
                            Text(fg.label).foregroundStyle(theme.muted)
                            Text(compareLine).font(.caption).foregroundStyle(theme.muted)
                        }
                        Spacer()
                    }
                }
                historyCard(pal)
                componentsCard
                Text("CNN Fear & Greed，7 个分项等权合成。0 极度恐惧，100 极度贪婪。")
                    .font(.caption).foregroundStyle(theme.muted)
            }
            .navigationTitle("恐贪指数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .environment(\.theme, theme)
    }

    private var compareLine: String {
        var parts: [String] = []
        if let p = fg.previousClose { parts.append("昨日 \(Int(p.rounded()))") }
        if let p = fg.previous1Week { parts.append("一周前 \(Int(p.rounded()))") }
        if let p = fg.previous1Month { parts.append("一月前 \(Int(p.rounded()))") }
        if let p = fg.previous1Year { parts.append("一年前 \(Int(p.rounded()))") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func historyCard(_ pal: Palette) -> some View {
        let all = fg.history ?? []
        let pts = Array(all.suffix(rangeDays))
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("历史走势").font(.headline)
                    Spacer()
                    Picker("区间", selection: $rangeDays) {
                        Text("1月").tag(22)
                        Text("3月").tag(66)
                        Text("1年").tag(365)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
                if pts.count < 2 {
                    Text("历史数据更新中，下次数据刷新后显示。")
                        .font(.subheadline).foregroundStyle(theme.muted)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    let diff = (pts.last?.score ?? 0) - (pts.first?.score ?? 0)
                    HStack {
                        Text("\(String(pts.first!.date.suffix(5))) → \(String(pts.last!.date.suffix(5)))")
                            .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                        Spacer()
                        Text(diff >= 0 ? "+\(Int(diff.rounded()))" : "\(Int(diff.rounded()))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(pal.trend(diff)).monospacedDigit()
                    }
                    Chart {
                        ForEach([25.0, 45.0, 55.0, 75.0], id: \.self) { band in
                            RuleMark(y: .value("分界", band))
                                .foregroundStyle(theme.line)
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        }
                        ForEach(pts) { p in
                            AreaMark(x: .value("日期", p.date), y: .value("恐贪", p.score))
                                .foregroundStyle(theme.accent.opacity(0.12))
                                .interpolationMethod(.catmullRom)
                        }
                        ForEach(pts) { p in
                            LineMark(x: .value("日期", p.date), y: .value("恐贪", p.score))
                                .foregroundStyle(theme.accent)
                                .interpolationMethod(.catmullRom)
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .chartXAxis(.hidden)
                    .frame(height: 170)
                    Text("虚线为极度恐惧/恐惧/中性/贪婪/极度贪婪分界（25/45/55/75）")
                        .font(.caption).foregroundStyle(theme.muted)
                }
            }
        }
    }

    @ViewBuilder
    private var componentsCard: some View {
        let comps = fg.components ?? []
        GlassCard {
            VStack(alignment: .leading, spacing: 4) {
                Text("分项").font(.headline).padding(.bottom, 6)
                if comps.isEmpty {
                    Text("分项数据更新中，下次数据刷新后显示。")
                        .font(.subheadline).foregroundStyle(theme.muted)
                } else {
                    ForEach(Array(comps.enumerated()), id: \.element.key) { i, c in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 8) {
                                    Text(c.name)
                                    Text(c.label).font(.caption)
                                        .foregroundStyle(theme.muted)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(theme.fill)
                                        Capsule().fill(componentColor(c.score))
                                            .frame(width: geo.size.width
                                                   * min(max(c.score, 0), 100) / 100)
                                    }
                                }
                                .frame(height: 6)
                            }
                            Text("\(Int(c.score.rounded()))")
                                .font(.headline).monospacedDigit()
                                .frame(width: 38, alignment: .trailing)
                        }
                        .padding(.vertical, 7)
                        if i < comps.count - 1 { ThemeDivider() }
                    }
                }
            }
        }
    }

    /// 分项条颜色：恐惧端绿、贪婪端红（红涨绿跌口径），国际口径反过来
    private func componentColor(_ score: Double) -> Color {
        let fearSide = score < 45, greedSide = score > 55
        if !fearSide && !greedSide { return theme.amber }
        let intl = store.user.upDownIntl
        if fearSide { return intl ? theme.red : theme.green }
        return intl ? theme.green : theme.red
    }
}
