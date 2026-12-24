import SwiftUI

/// 市场：顶部「限额 | 新闻」分段（限额在左默认），左右滑只切这两个面板。
struct MarketView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var panel = 0   // 0=限额 1=新闻
    @State private var feesExpanded = false

    var body: some View {
        NavigationStack {
            PageScroll {
                Picker("市场", selection: $panel) {
                    Text("限额").tag(0)
                    Text("新闻").tag(1)
                }
                .pickerStyle(.segmented)

                if panel == 0 { limitsPanel } else { newsPanel }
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

    private var limitsPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            GlassCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text("备选 \(store.backupFunds.count) 只")
                        .font(.headline).padding(.bottom, 4)
                    ForEach(Array(store.backupFunds.enumerated()), id: \.element.code) { i, f in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(f.name)
                                    statusTag(f)
                                }
                                Text("年费率 \(String(format: "%.2f", f.annualFee))%")
                                    .font(.caption).foregroundStyle(theme.muted).monospacedDigit()
                            }
                            Spacer()
                            Text(f.limit.map { "¥\(Fmt.daily($0).dropFirst())/日" } ?? "—")
                                .font(.headline).monospacedDigit()
                                .foregroundStyle(f.status == "open" ? theme.text : theme.muted)
                        }
                        .padding(.vertical, 7)
                        if i < store.backupFunds.count - 1 { ThemeDivider() }
                    }
                }
            }
            GlassCard {
                DisclosureGroup(isExpanded: $feesExpanded) {
                    VStack(spacing: 4) {
                        ForEach(store.allFundsByFee) { f in
                            HStack(spacing: 8) {
                                Text(f.name)
                                if store.user.holdings.contains(where: { $0.code == f.code }) {
                                    Tag(text: "持仓", color: theme.accent)
                                }
                                Spacer()
                                Text(feeBreakdown(f)).font(.caption)
                                    .foregroundStyle(theme.muted).monospacedDigit()
                                Text("\(String(format: "%.2f", f.annualFee))%")
                                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                                    .frame(width: 58, alignment: .trailing)
                                Text(f.buy > 0 ? "\(String(format: "%.2f", f.buy))%" : "0")
                                    .font(.caption).foregroundStyle(theme.muted)
                                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                            }
                            .padding(.vertical, 5)
                            .opacity(f.status == "open" ? 1 : 0.55)
                        }
                        Text("费率构成：管理+托管+销售服务；申购费为 1 折后（C 类 0），以支付宝显示为准。")
                            .font(.caption).foregroundStyle(theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("费率对比").font(.headline).foregroundStyle(theme.text)
                }
            }
        }
    }

    private func feeBreakdown(_ f: Fund) -> String {
        var s = String(format: "%.2f+%.2f", f.mgmt, f.cust)
        if let sales = f.sales { s += String(format: "+%.2f", sales) }
        return s
    }

    @ViewBuilder
    private func statusTag(_ f: Fund) -> some View {
        if f.status == "open" {
            EmptyView()
        } else if let cap = f.alipayCap {
            Tag(text: "支付宝限 ¥\(Fmt.daily(cap).dropFirst())/日", color: theme.amberText)
        } else if f.status == "failed" {
            Tag(text: "扣款失败", color: theme.red)
        } else {
            Tag(text: "暂停申购", color: theme.red)
        }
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
