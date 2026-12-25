import SwiftUI
import Charts

/// 市场：按主题分区（默认纳指100+持仓主题自动加入，设置里可改勾选），
/// 每主题指数走势 + 基金池（限额/费率/状态，天天基金渠道口径标注、
/// 用户手填优先）；恐贪只随美股主题出现。新闻面板保留。
struct MarketView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var panel = 0   // 0=主题 1=新闻
    @State private var expanded: Set<String> = []
    @State private var feesExpanded = false

    var body: some View {
        NavigationStack {
            PageScroll {
                Picker("市场", selection: $panel) {
                    Text("主题").tag(0)
                    Text("新闻").tag(1)
                }
                .pickerStyle(.segmented)

                if panel == 0 { themesPanel } else { newsPanel }
            }
            // 横滑切面板须横向占主导：只看横向位移时，竖滑的拇指弧线左漂
            // （尤其滑到底橡皮筋顶住后滑得更长）会误触切到新闻
            .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { v in
                let w = v.translation.width, h = v.translation.height
                guard abs(w) > 60, abs(w) > abs(h) * 2 else { return }
                panel = w < 0 ? 1 : 0
            })
            .navigationTitle("市场")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { SettingsGearButton() } }
        }
    }

    private var themesPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.effectiveMarketThemes.isEmpty {
                GlassCard {
                    Text("没选展示主题，去设置里勾几个。")
                        .foregroundStyle(theme.muted)
                }
            }
            ForEach(store.effectiveMarketThemes, id: \.self) { themeId in
                themeSection(themeId)
            }
            if store.effectiveMarketThemes.contains("nasdaq100") { feeCard }
            Text("限额/状态为天天基金渠道口径，可能与支付宝不同；"
                 + "你在支付宝看到的限额手填后优先。费率缺失显示“—”。")
                .font(.caption).foregroundStyle(theme.muted)
        }
    }

    @ViewBuilder
    private func themeSection(_ themeId: String) -> some View {
        let funds = store.themeFunds(themeId)
        let showAll = expanded.contains(themeId)
        let rows = showAll ? funds : Array(funds.prefix(12))
        GlassCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(MarketThemes.name(themeId)).font(.headline)
                    Text("\(funds.count) 只").font(.caption)
                        .foregroundStyle(theme.muted)
                    Spacer()
                    if MarketThemes.isUS(themeId),
                       let fg = store.limits?.fearGreed {
                        Tag(text: "恐贪 \(Int(fg.score.rounded())) · \(fg.label)",
                            color: theme.amberText)
                    }
                }
                .padding(.bottom, 2)
                if let idx = store.limits?.index(forTheme: themeId) {
                    indexLine(idx)
                } else {
                    Text("指数走势数据未就绪，先看基金池。")
                        .font(.caption).foregroundStyle(theme.muted)
                        .padding(.bottom, 4)
                }
                if funds.isEmpty {
                    Text("主题分类数据加载中。")
                        .font(.caption).foregroundStyle(theme.muted)
                }
                ForEach(Array(rows.enumerated()), id: \.element.code) { i, f in
                    fundRow(f)
                    if i < rows.count - 1 { ThemeDivider() }
                }
                if funds.count > 12 {
                    Button(showAll ? "收起" : "展开全部 \(funds.count) 只") {
                        if showAll { expanded.remove(themeId) }
                        else { expanded.insert(themeId) }
                    }
                    .font(.subheadline)
                    .padding(.top, 6)
                }
            }
        }
    }

    @ViewBuilder
    private func indexLine(_ idx: NdxInfo) -> some View {
        let pal = palette(store, theme)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(String(format: "%.2f", idx.close))
                    .font(.title3.weight(.bold)).monospacedDigit()
                Text((idx.deviationPct >= 0 ? "+" : "")
                         + String(format: "%.2f%%", idx.deviationPct))
                    .foregroundStyle(pal.trend(idx.deviationPct))
                    .monospacedDigit()
                Text("相对200日线").font(.caption).foregroundStyle(theme.muted)
                Spacer()
                Text(String(idx.date.suffix(5))).font(.caption)
                    .foregroundStyle(theme.muted).monospacedDigit()
            }
            if let series = idx.series, series.count >= 2 {
                Chart(series) { pt in
                    LineMark(x: .value("日期", pt.date),
                             y: .value("指数", pt.close))
                        .foregroundStyle(theme.accent)
                    if let ma = pt.ma200 {
                        LineMark(x: .value("日期", pt.date),
                                 y: .value("200日线", ma))
                            .foregroundStyle(theme.muted.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 90)
            }
        }
        .padding(.bottom, 6)
    }

    private func fundRow(_ f: Fund) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(f.name).lineLimit(1)
                    if store.user.holdings.contains(where: { $0.code == f.code }) {
                        Tag(text: "持仓", color: theme.accent)
                    }
                    statusTag(f)
                }
                Text(feeLine(f))
                    .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(limitLabel(f))
                    .font(.headline).monospacedDigit()
                    .foregroundStyle(f.status == "open" || f.status == "limited"
                                     ? theme.text : theme.muted)
                if let nav = f.nav, let nd = f.navDate {
                    Text("净值 \(String(format: "%.4f", nav)) · \(String(nd.suffix(5)))")
                        .font(.caption).foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 7)
        .opacity(f.status == "paused" ? 0.55 : 1)
    }

    private func limitLabel(_ f: Fund) -> String {
        if f.isUnknown { return "—" }
        if f.status == "paused" || f.status == "failed" {
            if let cap = f.alipayCap {
                return "¥\(Fmt.daily(cap).dropFirst())/日"
            }
            return "暂停"
        }
        guard let limit = f.limit else { return "不限额" }
        return limit > 0 ? "¥\(Fmt.daily(limit).dropFirst())/日" : "不限额"
    }

    private func feeLine(_ f: Fund) -> String {
        var parts: [String] = []
        if let annual = f.annualFee {
            parts.append("年费率 \(feeNum(annual))%")
        }
        if let buy = f.buy ?? f.purchaseFee {
            parts.append("申购费 \(buy > 0 ? feeNum(buy) + "%" : "0")")
        }
        if parts.isEmpty { parts.append("费率 —") }
        if let src = f.dataSource { parts.append(src) }
        return parts.joined(separator: " · ")
    }

    /// 费率数字：一位小数去末零（0.50→0.5、0.15→0.15、0→0、0.60%→0.6%）
    private func feeNum(_ v: Double) -> String {
        if v == 0 { return "0" }
        var s = String(format: "%.2f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    @ViewBuilder
    private func statusTag(_ f: Fund) -> some View {
        if f.status == "open" {
            EmptyView()
        } else if f.status == "limited" {
            Tag(text: "限大额", color: theme.amberText)
        } else if let cap = f.alipayCap {
            Tag(text: "支付宝限 ¥\(Fmt.daily(cap).dropFirst())/日", color: theme.amberText)
        } else if f.status == "failed" {
            Tag(text: "扣款失败", color: theme.red)
        } else if f.isUnknown {
            Tag(text: "状态未知", color: theme.muted)
        } else {
            Tag(text: "暂停申购", color: theme.red)
        }
    }


    /// 纳指费率对比（表头/去末零口径沿用用户 2026-12-25 定版）
    private var feeCard: some View {
        GlassCard {
            DisclosureGroup(isExpanded: $feesExpanded) {
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Text("基金")
                        Spacer()
                        Text("管理 托管 销售")
                        Text("年费率").frame(width: 58, alignment: .trailing)
                        Text("申购费").frame(width: 52, alignment: .trailing)
                    }
                    .font(.caption).foregroundStyle(theme.muted)
                    .padding(.bottom, 2)
                    ForEach(store.allFundsByFee) { f in
                        HStack(spacing: 8) {
                            Text(f.name)
                            if store.user.holdings.contains(where: { $0.code == f.code }) {
                                Tag(text: "持仓", color: theme.accent)
                            }
                            Spacer()
                            Text(feeBreakdown(f)).font(.caption)
                                .foregroundStyle(theme.muted).monospacedDigit()
                            Text(f.annualFee.map { "\(feeNum($0))%" } ?? "—")
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                                .frame(width: 58, alignment: .trailing)
                            Text(f.buy.map { $0 > 0 ? "\(feeNum($0))%" : "0" } ?? "—")
                                .font(.caption).foregroundStyle(theme.muted)
                                .monospacedDigit().frame(width: 52, alignment: .trailing)
                        }
                        .padding(.vertical, 5)
                        .opacity(f.status == "open" ? 1 : 0.55)
                    }
                    Text("申购费为 1 折后（C 类 0），以支付宝显示为准。")
                        .font(.caption).foregroundStyle(theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
                .padding(.top, 8)
            } label: {
                Text("纳指费率对比").font(.headline).foregroundStyle(theme.text)
            }
        }
    }
    private func feeBreakdown(_ f: Fund) -> String {
        "\(f.mgmt.map(feeNum) ?? "—") \(f.cust.map(feeNum) ?? "—") \(f.sales.map(feeNum) ?? "—")"
    }

    private var newsPanel: some View {
        let news = (store.limits?.news ?? []).filter {
            $0.url.hasPrefix("http://") || $0.url.hasPrefix("https://")
        }.prefix(5)
        return Group {
            if news.isEmpty {
                GlassCard { Text("暂无新闻").foregroundStyle(theme.muted) }
            } else {
                GlassCard {
                    VStack(spacing: 4) {
                        ForEach(Array(news.enumerated()), id: \.element.url) { i, n in
                            Link(destination: URL(string: n.url)!) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(n.title).foregroundStyle(theme.text)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(newsMeta(n)).font(.caption)
                                        .foregroundStyle(theme.muted)
                                }
                                .padding(.vertical, 8)
                            }
                            if i < news.count - 1 { ThemeDivider() }
                        }
                    }
                }
            }
        }
    }

    private func newsMeta(_ n: NewsItem) -> String {
        let t = n.publishedAt.count >= 16
            ? String(n.publishedAt.dropFirst(5).prefix(11)).replacingOccurrences(of: "T", with: " ")
            : ""
        return [n.source, t].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
