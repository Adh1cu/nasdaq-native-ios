import SwiftUI
import Charts

struct HoldingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var selectedCode: String?

    var body: some View {
        let pal = palette(store, theme)
        let rows = store.user.holdings
            .map { (h: $0, amount: store.estAmount($0), profit: store.estProfit($0)) }
            .sorted { $0.amount > $1.amount }
        let colors = pal.donutColors()
        NavigationStack {
            PageScroll {
                GlassCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(rows.isEmpty ? "—" : Fmt.money(store.totalAmount))
                            .font(theme.displayFont(size: 40))
                            .monospacedDigit()
                        HStack(spacing: 14) {
                            Text(rows.isEmpty ? "—" : Fmt.smoney(store.totalProfit))
                                .font(.headline).monospacedDigit()
                                .foregroundStyle(pal.trend(store.totalProfit))
                            if !rows.isEmpty {
                                Text("\(rows.count) 只").foregroundStyle(theme.muted)
                            }
                        }
                    }
                }
                // 记账入口：明确按钮进二级页，主界面仍以查看为主
                GlassCard {
                    HStack(spacing: 12) {
                        NavigationLink { RecordTradeView() } label: {
                            Label("记一笔", systemImage: "plus.circle.fill")
                                .font(.headline)
                        }
                        .buttonStyle(AccentButtonStyle(theme: theme))
                        NavigationLink { TradeListView() } label: {
                            Label("流水", systemImage: "list.bullet")
                        }
                        NavigationLink { PlanEditListView() } label: {
                            Label("定投计划", systemImage: "calendar")
                        }
                        Spacer()
                    }
                }
                if rows.isEmpty {
                    GlassCard { Text("暂无持仓").foregroundStyle(theme.muted) }
                } else {
                    GlassCard {
                        VStack(spacing: 4) {
                            ForEach(Array(rows.enumerated()), id: \.element.h.code) { i, r in
                                HStack(spacing: 12) {
                                    Circle().fill(colors[i % colors.count])
                                        .frame(width: 10, height: 10)
                                    Text(store.fund(r.h.code).name)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(Fmt.money(r.amount)).monospacedDigit()
                                        Text(Fmt.smoney(r.profit)).font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(pal.trend(r.profit))
                                    }
                                }
                                .padding(.vertical, 8)
                                if i < rows.count - 1 { ThemeDivider() }
                            }
                        }
                    }
                    if store.totalAmount > 0 {
                        GlassCard {
                            VStack(spacing: 10) {
                                donutChart(rows: rows, colors: colors)
                                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                                    GridItem(.flexible(), alignment: .leading)],
                                          spacing: 6) {
                                    ForEach(Array(rows.enumerated()), id: \.element.h.code) { i, r in
                                        Button {
                                            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                                selectedCode = selectedCode == r.h.code ? nil : r.h.code
                                            }
                                        } label: {
                                            HStack(spacing: 6) {
                                                Circle().fill(colors[i % colors.count])
                                                    .frame(width: 8, height: 8)
                                                Text(store.fund(r.h.code).name).font(.caption)
                                                Text(String(format: "%.1f%%", r.amount / store.totalAmount * 100))
                                                    .font(.caption).foregroundStyle(theme.muted)
                                                    .monospacedDigit()
                                            }
                                            .opacity(selectedCode == nil || selectedCode == r.h.code ? 1 : 0.4)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("持仓")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { SettingsGearButton() } }
        }
    }

    /// 饼图点选（用户 2026-12-25 定）：点哪块中心显示哪只（金额/占比/投了多少/投了多久），
    /// 选中块向外弹出变亮、其他变淡，弹性动画；再点同一块恢复总金额。
    @ViewBuilder
    private func donutChart(rows: [(h: Holding, amount: Double, profit: Double)],
                            colors: [Color]) -> some View {
        let selected = rows.first { $0.h.code == selectedCode }
        Chart(Array(rows.enumerated()), id: \.element.h.code) { i, r in
            let isSel = selectedCode == r.h.code
            SectorMark(angle: .value("金额", r.amount),
                       innerRadius: .ratio(0.62),
                       outerRadius: .ratio(isSel ? 1.0 : 0.92),
                       angularInset: 1.5)
                .foregroundStyle(colors[i % colors.count]
                    .opacity(selectedCode == nil || isSel ? 1 : 0.30))
                .cornerRadius(4)
        }
        .frame(height: 240)
        .chartLegend(.hidden)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: selectedCode)
        .overlay {
            VStack(spacing: 2) {
                if let sel = selected {
                    Text(store.fund(sel.h.code).name).font(.headline)
                    Text(Fmt.money(sel.amount))
                        .font(.title3.weight(.bold)).monospacedDigit()
                    Text(String(format: "%.1f%%", sel.amount / store.totalAmount * 100))
                        .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                    Text(investedLine(sel.h))
                        .font(.caption).foregroundStyle(theme.muted)
                        .multilineTextAlignment(.center)
                } else {
                    Text(Fmt.money(store.totalAmount))
                        .font(.headline).monospacedDigit()
                    Text("点一块看明细").font(.caption).foregroundStyle(theme.muted)
                }
            }
            .frame(width: 130)
            .allowsHitTesting(false)
        }
        .overlay {
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { loc in
                        pickSlice(at: loc, size: geo.size, rows: rows)
                    }
            }
        }
    }

    private func investedLine(_ h: Holding) -> String {
        let cost = h.cost ?? (h.amount - h.profit)
        var parts = ["投了 \(Fmt.money(cost))"]
        if let periods = h.periods, periods > 0 {
            parts.append("已投 \(periods) 期")
        } else if let seen = h.firstSeenAt, seen.count >= 10 {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: String(seen.prefix(10))) {
                let days = max(0, Calendar.current.dateComponents(
                    [.day], from: d, to: Date()).day ?? 0)
                parts.append(days >= 30 ? "投了约 \(days / 30) 个月" : "投了 \(days) 天")
            }
        }
        return parts.joined(separator: " · ")
    }

    /// 按点击角度选块：SectorMark 从正上方顺时针排（与 rows 顺序一致）
    private func pickSlice(at loc: CGPoint, size: CGSize,
                           rows: [(h: Holding, amount: Double, profit: Double)]) {
        let cx = size.width / 2, cy = size.height / 2
        let dx = loc.x - cx, dy = loc.y - cy
        let dist = sqrt(dx * dx + dy * dy)
        let outer = min(size.width, size.height) / 2
        guard dist > outer * 0.55, dist < outer * 1.05, store.totalAmount > 0 else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                selectedCode = nil
            }
            return
        }
        var frac = atan2(dx, -dy) / (2 * Double.pi)   // 正上方为 0，顺时针为正
        if frac < 0 { frac += 1 }
        var acc = 0.0
        for r in rows {
            acc += r.amount / store.totalAmount
            if frac <= acc {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    selectedCode = selectedCode == r.h.code ? nil : r.h.code
                }
                return
            }
        }
    }
}
