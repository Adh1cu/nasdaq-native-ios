import SwiftUI
import Charts

struct HoldingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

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
                                Chart(Array(rows.enumerated()), id: \.element.h.code) { i, r in
                                    SectorMark(angle: .value("金额", r.amount),
                                               innerRadius: .ratio(0.62),
                                               angularInset: 1.5)
                                        .foregroundStyle(colors[i % colors.count])
                                        .cornerRadius(4)
                                }
                                .frame(height: 220)
                                .chartLegend(.hidden)
                                .overlay {
                                    Text(Fmt.money(store.totalAmount))
                                        .font(.headline).monospacedDigit()
                                }
                                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                                    GridItem(.flexible(), alignment: .leading)],
                                          spacing: 6) {
                                    ForEach(Array(rows.enumerated()), id: \.element.h.code) { i, r in
                                        HStack(spacing: 6) {
                                            Circle().fill(colors[i % colors.count])
                                                .frame(width: 8, height: 8)
                                            Text(store.fund(r.h.code).name).font(.caption)
                                            Text(String(format: "%.1f%%", r.amount / store.totalAmount * 100))
                                                .font(.caption).foregroundStyle(theme.muted)
                                                .monospacedDigit()
                                        }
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
}
