import SwiftUI

/// 手动记账：持仓页「记一笔」二级页（主界面以查看为主，入口明确防误触）。
/// 选基金（持仓优先+目录搜索）、买入/卖出、金额（卖出可按份额）、
/// 日期默认今天；先待确认，净值更新后自动换算份额确认。
struct RecordTradeView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var kind = "buy"
    @State private var query = ""
    @State private var picked: FundCandidate?
    @State private var amountText = ""
    @State private var sharesText = ""
    @State private var sellByShares = false
    @State private var date = Date()
    @State private var errorText: String?
    @FocusState private var amountFocused: Bool

    var body: some View {
        Form {
            Section("基金") {
                if let picked {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(picked.name)
                            Text(picked.code).font(.caption)
                                .foregroundStyle(theme.muted).monospacedDigit()
                        }
                        Spacer()
                        Button("换一只") { self.picked = nil }
                    }
                } else {
                    TextField("搜基金名或代码（持仓在前）", text: $query)
                        .autocorrectionDisabled()
                    ForEach(store.searchFunds(query)) { c in
                        Button {
                            picked = c
                            if store.user.holdings.contains(where: { $0.code == c.code }) == false {
                                kind = "buy"
                            }
                        } label: {
                            HStack {
                                Text(c.name).foregroundStyle(theme.text)
                                Spacer()
                                if store.user.holdings.contains(where: { $0.code == c.code }) {
                                    Tag(text: "持仓", color: theme.accent)
                                }
                                Text(c.code).font(.caption)
                                    .foregroundStyle(theme.muted).monospacedDigit()
                            }
                        }
                    }
                    if store.catalog == nil {
                        Text("基金目录加载中，先只能选持仓里的。")
                            .font(.caption).foregroundStyle(theme.muted)
                    }
                }
            }
            Section("方向") {
                Picker("方向", selection: $kind) {
                    Text("买入/加仓").tag("buy")
                    Text("卖出/减仓").tag("sell")
                }
                .pickerStyle(.segmented)
                if kind == "sell" {
                    Picker("卖出方式", selection: $sellByShares) {
                        Text("按金额").tag(false)
                        Text("按份额").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if let picked,
                       let h = store.user.holdings.first(where: { $0.code == picked.code }) {
                        Text("当前持有 \(Fmt.money(store.estAmount(h)))"
                             + ((h.shares ?? 0) > 0
                                ? " · \(String(format: "%.2f", h.shares ?? 0)) 份" : ""))
                            .font(.caption).foregroundStyle(theme.muted)
                    }
                }
            }
            Section(kind == "sell" && sellByShares ? "份额" : "金额") {
                if kind == "sell" && sellByShares {
                    TextField("卖出份额", text: $sharesText)
                        .keyboardType(.decimalPad)
                        .focused($amountFocused)
                } else {
                    TextField(kind == "buy" ? "买入金额（元）" : "卖出金额（元）",
                              text: $amountText)
                        .keyboardType(.decimalPad)
                        .focused($amountFocused)
                }
                DatePicker("操作日期", selection: $date,
                           in: ...Date(), displayedComponents: .date)
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(theme.red) }
            }
            Section {
                Button("记下这一笔") { submit() }
                    .font(.headline)
                    .disabled(picked == nil)
                Text("先记为待确认，净值更新后自动换算份额确认；"
                     + "记错了去流水里删，会自动回滚。")
                    .font(.caption).foregroundStyle(theme.muted)
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle("记一笔")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { amountFocused = false }
            }
        }
        .task { await store.ensureCatalog() }
    }

    private func submit() {
        guard let picked else { return }
        let amount = Double(amountText) ?? 0
        let shares = (kind == "sell" && sellByShares)
            ? Double(sharesText) : nil
        if kind == "sell" && sellByShares && shares == nil {
            errorText = "份额填个数字"
            return
        }
        if let err = store.addTrade(code: picked.code, name: picked.name,
                                    kind: kind, amount: amount,
                                    sellShares: shares, date: date) {
            errorText = err
        } else {
            dismiss()
        }
    }
}

/// 流水：查看/删除（删除回滚持仓影响），待确认标明状态。
struct TradeListView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var deleting: TradeRecord?

    var body: some View {
        List {
            if store.user.transactions.isEmpty {
                Text("还没有流水。在持仓页点「记一笔」记加仓/减仓。")
                    .foregroundStyle(theme.muted)
            }
            ForEach(store.user.transactions.reversed()) { t in
                HStack(spacing: 10) {
                    Tag(text: t.kind == "buy" ? "买入" : "卖出",
                        color: t.kind == "buy" ? theme.red : theme.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.fund(t.code).name)
                        Text(tradeMeta(t)).font(.caption)
                            .foregroundStyle(theme.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Fmt.money(t.amount)).monospacedDigit()
                        if t.isPending {
                            Text("待确认").font(.caption)
                                .foregroundStyle(theme.amberText)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { deleting = t } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle("流水")
        .confirmationDialog("删除这一笔？", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible) {
            Button("删除并回滚", role: .destructive) {
                if let t = deleting { store.deleteTrade(id: t.id) }
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            Text("已确认的会把份额和成本还原回去。")
        }
    }

    private func tradeMeta(_ t: TradeRecord) -> String {
        var parts = [t.date]
        if let sh = t.shares {
            parts.append(String(format: "%.2f 份", sh))
        }
        if let nd = t.navDateUsed {
            parts.append("净值 \(String(nd.suffix(5))) 确认")
        }
        return parts.joined(separator: " · ")
    }
}

/// 定投计划编辑：每只持仓金额+周期+状态，改完即时生效（今日应扣/日均重算）。
struct PlanEditListView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            ForEach(store.user.holdings) { h in
                NavigationLink {
                    PlanEditView(code: h.code)
                } label: {
                    HStack {
                        Text(store.fund(h.code).name)
                        Spacer()
                        Text(planLabel(h)).foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle("定投计划")
    }

    private func planLabel(_ h: Holding) -> String {
        if h.planState == "none" || h.plan <= 0 { return "无定投" }
        let cycle: String
        switch h.cycle.frequency {
        case .daily: cycle = "每日"
        case .weekly: cycle = "每周"
        case .monthly: cycle = "每月"
        case .unknown: cycle = "周期未知"
        }
        return "\(cycle) \(Fmt.money(h.plan))"
            + (h.planState == "paused" ? " · 已暂停" : "")
    }
}

struct PlanEditView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var code: String

    @State private var amountText = ""
    @State private var frequency = "daily"
    @State private var weekday = 2        // 周一
    @State private var dayOfMonth = 1
    @State private var state = "active"
    @State private var loaded = false

    var body: some View {
        Form {
            Section("每期金额") {
                TextField("金额（元）", text: $amountText)
                    .keyboardType(.decimalPad)
            }
            Section("周期") {
                Picker("周期", selection: $frequency) {
                    Text("每日").tag("daily")
                    Text("每周").tag("weekly")
                    Text("每月").tag("monthly")
                }
                .pickerStyle(.segmented)
                if frequency == "weekly" {
                    Picker("扣款日", selection: $weekday) {
                        Text("周一").tag(2); Text("周二").tag(3)
                        Text("周三").tag(4); Text("周四").tag(5)
                        Text("周五").tag(6)
                    }
                }
                if frequency == "monthly" {
                    Picker("扣款日", selection: $dayOfMonth) {
                        ForEach(1...28, id: \.self) { Text("每月 \($0) 号").tag($0) }
                    }
                }
            }
            Section("状态") {
                Picker("状态", selection: $state) {
                    Text("进行中").tag("active")
                    Text("已暂停").tag("paused")
                    Text("无定投").tag("none")
                }
                .pickerStyle(.segmented)
            }
            Section {
                Button("保存") { save() }.font(.headline)
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle(store.fund(code).name)
        .onAppear { loadOnce() }
    }

    private func loadOnce() {
        guard !loaded, let h = store.user.holdings.first(where: { $0.code == code })
        else { return }
        loaded = true
        amountText = h.plan > 0 ? String(format: "%g", h.plan) : ""
        frequency = h.cycle.frequency == .unknown ? "daily" : h.cycle.frequency.rawValue
        weekday = h.cycle.weekday ?? 2
        dayOfMonth = h.cycle.dayOfMonth ?? 1
        state = h.planState ?? (h.plan > 0 ? "active" : "none")
        if state == "unknown" { state = h.plan > 0 ? "active" : "none" }
    }

    private func save() {
        let amount = Double(amountText) ?? 0
        var cycle = PlanCycle(frequency: PlanCycle.Frequency(rawValue: frequency) ?? .daily,
                              interval: 1)
        if frequency == "weekly" { cycle.weekday = weekday }
        if frequency == "monthly" { cycle.dayOfMonth = dayOfMonth }
        store.updatePlan(code: code,
                         amount: state == "none" ? 0 : amount,
                         cycle: cycle, state: state)
        dismiss()
    }
}
