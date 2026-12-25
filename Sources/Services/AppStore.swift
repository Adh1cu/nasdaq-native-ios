import Foundation
import WidgetKit

@MainActor
final class AppStore: ObservableObject {
    @Published var limits: LimitsData?
    @Published var user = UserData()
    @Published var loadError: String?

    // 数据源：线上 limits.json（裸 JSON，非 Hexo 包裹页）；失败用缓存，再失败用包内副本
    private let remoteURL = URL(string: "https://adh1cu.github.io/nasdaq/limits.json")!

    func load() async {
        loadUser()
        var remoteOK = false
        if let data = try? await URLSession.shared.data(from: remoteURL).0,
           let decoded = decode(data) {
            limits = decoded
            remoteOK = true
            try? data.write(to: cacheURL)
        } else if let data = try? Data(contentsOf: cacheURL), let decoded = decode(data) {
            limits = decoded
        } else if let url = Bundle.main.url(forResource: "limits", withExtension: "json"),
                  let data = try? Data(contentsOf: url), let decoded = decode(data) {
            limits = decoded
        } else {
            loadError = "限额数据加载失败"
        }
        inferSharesIfNeeded()
        recordSnapshot()
        if remoteOK { checkLimitChanges() }
        writeWidgetSnapshot()
        if user.limitAlertsEnabled {
            await LimitAlert.requestAuthorizationIfNeeded()
            LimitAlert.scheduleNext()
        }
    }

    /// 后台刷新（BGAppRefresh）：拉最新 limits.json，对比限额，变了发本地通知
    func backgroundRefresh() async {
        loadUser()
        if let data = try? await URLSession.shared.data(from: remoteURL).0,
           let decoded = decode(data) {
            limits = decoded
            try? data.write(to: cacheURL)
            checkLimitChanges()
            writeWidgetSnapshot()
        }
        if user.limitAlertsEnabled { LimitAlert.scheduleNext() }
    }

    // MARK: - 限额变化对比
    private var limitStateURL: URL { docs.appendingPathComponent("limit-alert-state.json") }
    private func currentLimitStates() -> [String: LimitState] {
        var states: [String: LimitState] = [:]
        for h in user.holdings {
            let f = fund(h.code)
            if let cap = f.cap {
                states[h.code] = LimitState(status: f.status,
                                            cap: cap.isInfinite ? nil : cap,
                                            unlimited: cap.isInfinite)
            } else {
                states[h.code] = LimitState(status: f.status, cap: nil, unlimited: false)
            }
        }
        return states
    }
    /// 与上次记录对比：首次/新持仓只记基线不通知；持仓限额真变了才汇总发一条。
    /// 开关关着时也更新基线，重新打开不会补发旧变化。
    func checkLimitChanges() {
        guard limits != nil, !user.holdings.isEmpty else { return }
        let current = currentLimitStates()
        let previous = (try? Data(contentsOf: limitStateURL))
            .flatMap { try? JSONDecoder().decode([String: LimitState].self, from: $0) } ?? [:]
        var changes: [String] = []
        for h in user.holdings {
            guard let old = previous[h.code], let new = current[h.code], old != new
            else { continue }
            changes.append("\(fund(h.code).name) \(old.display) → \(new.display)")
        }
        if let data = try? JSONEncoder().encode(current) {
            try? data.write(to: limitStateURL, options: .atomic)
        }
        guard user.limitAlertsEnabled, !changes.isEmpty else { return }
        let body = changes.count <= 3
            ? changes.joined(separator: "；")
            : changes.prefix(3).joined(separator: "；") + " 等 \(changes.count) 只"
        LimitAlert.notify(title: "限额变了", body: body,
                          identifier: "limit-" + (limits?.updatedAt ?? "")
                              + "-" + changes.joined(separator: ","))
    }

    // MARK: - 小组件快照
    func writeWidgetSnapshot() {
        SharedStore.writeSnapshot(WidgetSnapshot(
            actualPerDay: actualPerDay, plannedPerDay: plannedPerDay,
            limitGap: limitGap, totalAmount: totalAmount,
            totalProfit: totalProfit, holdingsCount: user.holdings.count,
            updatedAt: ISO8601DateFormatter().string(from: Date())))
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func decode(_ data: Data) -> LimitsData? {
        guard var d = try? JSONDecoder().decode(LimitsData.self, from: data) else { return nil }
        for (code, _) in d.funds { d.funds[code]?.code = code }
        return d
    }
    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var cacheURL: URL { docs.appendingPathComponent("limits-cache.json") }
    private var userURL: URL { docs.appendingPathComponent("user-data.json") }

    func loadUser() {
        if let data = try? Data(contentsOf: userURL),
           let u = try? JSONDecoder().decode(UserData.self, from: data) { user = u }
    }
    func saveUser() {
        if let data = try? JSONEncoder().encode(user) { try? data.write(to: userURL) }
        writeWidgetSnapshot()
    }

    // MARK: - 基金合并（对齐网页版 fundOf）
    func fund(_ code: String) -> Fund {
        let base = FundPool.of(code)
        var f = Fund(code: code, name: base?.name ?? limits?.funds[code]?.name ?? code,
                     mgmt: base?.mgmt ?? 0, cust: base?.cust ?? 0, sales: base?.sales,
                     buy: base?.buy ?? 0, status: base?.status ?? "paused",
                     limit: base?.limit, alipayLimit: base?.alipayLimit)
        if let r = limits?.funds[code] {
            if r.status != "unknown" {
                f.status = r.status; f.limit = r.limit
                if base?.status == "failed" && r.status == "paused" { f.status = "failed" }
            }
            if let nav = r.nav, nav > 0 { f.nav = nav; f.navDate = r.navDate }
            if let hist = r.navHistory, hist.count >= 2 { f.navHistory = hist }
        }
        if let ov = user.overrides[code] {
            if let s = ov.status { f.status = s }
            if let l = ov.limit { f.limit = l }
            if let a = ov.alipayLimit { f.alipayLimit = a }
        }
        return f
    }

    // MARK: - 估算与投入（对齐网页版 estAmount/estProfit/deductOf）
    func estAmount(_ h: Holding) -> Double {
        let f = fund(h.code)
        if let s = h.shares, s > 0, let nav = f.nav, nav > 0 { return s * nav }
        return h.amount
    }
    func estProfit(_ h: Holding) -> Double {
        estAmount(h) - (h.cost ?? (h.amount - h.profit))
    }
    func deduct(_ h: Holding) -> Double {
        guard let cap = fund(h.code).cap else { return 0 }
        return min(max(h.plan, 0), cap)
    }

    var totalAmount: Double { user.holdings.reduce(0) { $0 + estAmount($1) } }
    var totalProfit: Double { user.holdings.reduce(0) { $0 + estProfit($1) } }
    var actualPerDay: Double { user.holdings.reduce(0) { $0 + deduct($1) } }
    var plannedPerDay: Double { user.holdings.reduce(0) { $0 + max($1.plan, 0) } }
    var missingPlan: [Holding] {
        user.holdings.filter { $0.plan <= 0 && fund($0.code).status == "open" }
    }
    var limitGap: Double {
        user.holdings.reduce(0) { acc, h in
            let gap = max(0, h.plan - deduct(h))
            return acc + (fund(h.code).cap == nil ? 0 : gap)
        }
    }
    var blockedGap: Double {
        user.holdings.reduce(0) { acc, h in
            let gap = max(0, h.plan - deduct(h))
            return acc + (fund(h.code).cap == nil ? gap : 0)
        }
    }
    var navNote: String? {
        let dates = Set(user.holdings.compactMap { h -> String? in
            let f = fund(h.code)
            return (h.shares ?? 0) > 0 && (f.nav ?? 0) > 0 ? f.navDate : nil
        }).sorted()
        guard let last = dates.last else { return nil }
        return "估算 · 净值 \(String(last.suffix(5)))"
    }
    /// 每日收益（收益日历）：份额 × 当日净值涨跌，按净值日期聚合。
    /// 份额缺失时用金额/最新净值推。历史净值来自 limits.json nav_history，
    /// 没有历史的基金不计入（不编造）；返回升序 [(日期, 当日收益, 各只明细)]。
    struct DayProfit: Identifiable {
        var id: String { date }
        var date: String
        var total: Double
        var byFund: [(code: String, profit: Double)]
    }
    var dailyProfits: [DayProfit] {
        var byDate: [String: [String: Double]] = [:]
        for h in user.holdings {
            let f = fund(h.code)
            guard let hist = f.navHistory, hist.count >= 2 else { continue }
            let shares: Double
            if let sh = h.shares, sh > 0 { shares = sh }
            else if let nav = f.nav, nav > 0, h.amount > 0 { shares = h.amount / nav }
            else { continue }
            for i in 1..<hist.count {
                let gain = shares * (hist[i].nav - hist[i - 1].nav)
                byDate[hist[i].date, default: [:]][h.code, default: 0] += gain
            }
        }
        return byDate.keys.sorted().map { date in
            let funds = byDate[date] ?? [:]
            return DayProfit(date: date,
                             total: funds.values.reduce(0, +),
                             byFund: funds.map { (code: $0.key, profit: $0.value) }
                                 .sorted { abs($0.profit) > abs($1.profit) })
        }
    }
    /// 昨日收益：最近一个有净值的交易日（QDII 净值滞后，日期一并给 UI 标注）
    var yesterdayProfit: DayProfit? { dailyProfits.last }

    /// 备选池：未持有，可申购在前、年费率升序
    var backupFunds: [Fund] {
        let held = Set(user.holdings.map(\.code))
        return FundPool.all.filter { !held.contains($0.code) }.map { fund($0.code) }
            .sorted { a, b in
                (a.status == "open" ? 0 : 1) != (b.status == "open" ? 0 : 1)
                    ? (a.status == "open" ? 0 : 1) < (b.status == "open" ? 0 : 1)
                    : (a.annualFee != b.annualFee ? a.annualFee < b.annualFee : a.code < b.code)
            }
    }
    var allFundsByFee: [Fund] {
        FundPool.all.map { fund($0.code) }.sorted { a, b in
            a.annualFee != b.annualFee ? a.annualFee < b.annualFee
                : ((a.status == "open" ? 0 : 1) != (b.status == "open" ? 0 : 1)
                    ? (a.status == "open" ? 0 : 1) < (b.status == "open" ? 0 : 1)
                    : a.code < b.code)
        }
    }

    // MARK: - 快照 / 份额推算
    private func inferSharesIfNeeded() {
        var changed = false
        for i in user.holdings.indices {
            var h = user.holdings[i]
            if h.cost == nil { h.cost = h.amount - h.profit; changed = true }
            if (h.shares ?? 0) <= 0, h.amount > 0, let nav = fund(h.code).nav, nav > 0 {
                h.shares = h.amount / nav; changed = true
            }
            user.holdings[i] = h
        }
        if changed { saveUser() }
    }
    func recordSnapshot() {
        guard !user.holdings.isEmpty, totalAmount > 0 else { return }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"; fmt.locale = Locale(identifier: "en_US_POSIX")
        let key = fmt.string(from: Date())
        let snap = Snapshot(d: key,
                            total: (totalAmount * 100).rounded() / 100,
                            profit: (totalProfit * 100).rounded() / 100)
        if user.snapshots.last?.d == key {
            user.snapshots[user.snapshots.count - 1] = snap
        } else {
            user.snapshots.append(snap)
        }
        user.snapshots = Array(user.snapshots.suffix(400))
        saveUser()
    }

    // MARK: - 备份（兼容网页版格式）
    func exportBackupData() -> Data? {
        let backup = WebBackup(
            app: "nasdaq-dca", version: 1,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            state: .init(pending: user.pending, overrides: user.overrides, holdings: user.holdings),
            snapshots: user.snapshots)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(backup)
    }
    func importBackup(_ data: Data) -> Bool {
        // 先按网页版备份解，再按原生 UserData 解
        if let b = try? JSONDecoder().decode(WebBackup.self, from: data), let st = b.state {
            user.holdings = st.holdings
            user.pending = st.pending ?? 0
            user.overrides = st.overrides ?? [:]
            if let snaps = b.snapshots { user.snapshots = snaps }
        } else if let u = try? JSONDecoder().decode(UserData.self, from: data), !u.holdings.isEmpty {
            user = u
        } else {
            return false
        }
        inferSharesIfNeeded()
        saveUser()
        recordSnapshot()
        return true
    }
    func removeHolding(code: String) {
        user.holdings.removeAll { $0.code == code }
        saveUser()
    }
    func clearAll() {
        // 清空持仓与设置数据，主题/涨跌偏好保留（对齐网页版）
        let keep = (user.upDownIntl, user.themePreset, user.themeAccentHex, user.themeTexture)
        let keepAlerts = (user.limitAlertsEnabled, user.importGuideEnabled)
        user = UserData()
        user.upDownIntl = keep.0; user.themePreset = keep.1
        user.themeAccentHex = keep.2; user.themeTexture = keep.3
        user.limitAlertsEnabled = keepAlerts.0; user.importGuideEnabled = keepAlerts.1
        saveUser()
    }
}
