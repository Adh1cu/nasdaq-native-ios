import SwiftUI
import Charts

struct HomeView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var showSettings = false
    @State private var showImport = false
    @State private var pendingText = ""

    var body: some View {
        let pal = palette(store, theme)
        NavigationStack {
            PageScroll {
                totalCard(pal)
                if store.user.holdings.isEmpty {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("还没有数据，先截图导入。").font(.headline)
                            Button { showImport = true } label: {
                                Label("截图导入", systemImage: "photo.on.rectangle")
                            }
                            .buttonStyle(AccentButtonStyle(theme: theme))
                        }
                    }
                } else {
                    reconcileCard
                }
                chartCard(pal)
                if let fg = store.limits?.fearGreed { fearGreedCard(fg, pal) }
                if let updated = store.limits?.updatedAt {
                    Text("限额数据更新 \(updated.replacingOccurrences(of: "T", with: " ").prefix(16)) · 以基金公司公告与支付宝显示为准")
                        .font(.caption).foregroundStyle(theme.muted)
                }
                if let err = store.loadError {
                    Text(err).font(.caption).foregroundStyle(theme.red)
                }
            }
            .navigationTitle("主页")
            .toolbar {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("设置")
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showImport) {
                NavigationStack { ImportView(mode: .full) }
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
                ThemeDivider().padding(.vertical, 4)
                HStack {
                    Text("买入待确认").foregroundStyle(theme.muted)
                    Spacer()
                    Text("¥").foregroundStyle(theme.muted)
                    TextField("0.00", text: $pendingText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 110).monospacedDigit()
                        .onSubmit(commitPending)
                        .onChange(of: pendingText) { _, _ in commitPending() }
                }
                .font(.body)
            }
        }
    }

    private func commitPending() {
        let v = Double(pendingText.replacingOccurrences(of: ",", with: "")) ?? 0
        if v != store.user.pending {
            store.user.pending = v
            store.saveUser()
        }
    }

    private var reconcileCard: some View {
        GlassCard {
            Group {
                if !store.missingPlan.isEmpty {
                    Label("\(store.missingPlan.count) 只计划没截全。补截计划页，已暂停的计划也要截。",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.amberText)
                } else {
                    let actual = store.actualPerDay
                    let days = actual > 0 ? store.user.pending / actual : 0
                    let whole = actual > 0 && abs(days - days.rounded()) < 0.01 && days >= 1
                    if whole {
                        Label("对账相符", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(theme.green)
                    } else {
                        let off = actual > 0
                            ? abs(store.user.pending - max(1, days.rounded()) * actual)
                            : store.user.pending
                        Label("对不上 \(Fmt.money(off))。重新截：①支付宝「基金」首页顶部（总金额+待确认）②「基金 → 持有」持仓列表，两张同一时间截。",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.red)
                    }
                }
            }
            .font(.subheadline)
        }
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
                    .frame(width: 130, height: 78)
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
    }
}
