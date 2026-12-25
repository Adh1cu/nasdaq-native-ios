import Foundation
import WidgetKit

@MainActor
final class AppStore: ObservableObject {
    @Published var limits: LimitsData?
    @Published var catalog: FundCatalogFile?
    @Published var themesFile: ThemesFile?
    @Published var purchase: PurchaseFile?
    @Published var user = UserData()
    @Published var loadError: String?
    /// 用户数据文件存在但解码失败：禁止 saveUser 覆盖原文件（保旧数据优先）
    private(set) var userDataLoadFailed = false

    // 数据源：线上 limits.json（裸 JSON，非 Hexo 包裹页）；失败用缓存，再失败用包内副本
    private let remoteURL = URL(string: "https://adh1cu.github.io/nasdaq/limits.json")!

    func load() async {
        loadUser()
        await loadCatalog()
        var remoteOK = false
        if let data = try? await URLSession.shared.data(from: remoteURL).0,
           let decoded = decode(data) {
            limits = mergedWithBundled(decoded)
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
        await loadStaticShards()
        inferSharesIfNeeded()
        confirmPendingTrades()
        recordSnapshot()
        if remoteOK { checkLimitChanges() }
        refreshDailyProfitNotification()
        writeWidgetSnapshot()
        if user.limitAlertsEnabled || user.dailyProfitAlertsEnabled {
            await LimitAlert.requestAuthorizationIfNeeded()
            LimitAlert.scheduleNext()
        }
    }

    /// 后台刷新（BGAppRefresh）：拉最新 limits.json，对比限额，变了发本地通知
    func backgroundRefresh() async {
        loadUser()
        if let data = try? await URLSession.shared.data(from: remoteURL).0,
           let decoded = decode(data) {
            limits = mergedWithBundled(decoded)
            try? data.write(to: cacheURL)
            await loadStaticShards()
            confirmPendingTrades()
            checkLimitChanges()
            refreshDailyProfitNotification()
            writeWidgetSnapshot()
        }
        if user.limitAlertsEnabled || user.dailyProfitAlertsEnabled {
            LimitAlert.scheduleNext()
        }
    }

    // MARK: - 全市场基金目录（funds.json，周更静态文件，零维护）
    private let catalogRemoteURL = URL(string: "https://adh1cu.github.io/nasdaq/funds.json")!
    private var catalogCacheURL: URL { docs.appendingPathComponent("funds-cache.json") }
    private var catalogTask: Task<Void, Never>?

    /// 目录加载：缓存 → 包内副本先可用（识别不等人），再拉线上更新缓存。
    /// 索引构建放后台（3 万只），建好后 FundMatcher 才有全量匹配能力；
    /// 目录没就绪时 OCR 匹配返回未匹配+原文，不猜。
    func loadCatalog() async {
        if catalogTask == nil {
            catalogTask = Task { await self.doLoadCatalog() }
        }
        await catalogTask?.value
    }
    /// 导入识别前确保目录索引就绪
    func ensureCatalog() async { await loadCatalog() }

    private func doLoadCatalog() async {
        func decodeCatalog(_ data: Data) -> FundCatalogFile? {
            guard let f = try? JSONDecoder().decode(FundCatalogFile.self, from: data),
                  f.funds.count > 1000 else { return nil }
            return f
        }
        var loaded: FundCatalogFile?
        if let data = try? Data(contentsOf: catalogCacheURL) {
            loaded = decodeCatalog(data)
        }
        if loaded == nil,
           let url = Bundle.main.url(forResource: "funds", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            loaded = decodeCatalog(data)
        }
        if let loaded {
            catalog = loaded
            let funds = loaded.funds
            await Task.detached(priority: .userInitiated) {
                FundMatcher.shared.rebuild(catalog: funds)
            }.value
            refreshCustomWords()
        }
        // 线上更新（静态托管自动 gzip；失败静默用缓存/包内）
        if let data = try? await URLSession.shared.data(from: catalogRemoteURL).0,
           let fresh = decodeCatalog(data),
           fresh.generatedAt != catalog?.generatedAt {
            try? data.write(to: catalogCacheURL, options: .atomic)
            catalog = fresh
            let funds = fresh.funds
            await Task.detached(priority: .utility) {
                FundMatcher.shared.rebuild(catalog: funds)
            }.value
            refreshCustomWords()
        }
    }

    /// Vision customWords 注入策略：基础词 + 当前持仓基金全名（最可能再被
    /// 录到的）+ 热门主题词，封顶约 80 个。3 万只全塞会拖慢 Vision 且
    /// 稀释纠偏权重；新基金靠目录匹配兜底，不靠 customWords。
    func refreshCustomWords() {
        var words = OCRParser.baseCustomWords
        for h in user.holdings {
            if let name = FundMatcher.shared.name(of: h.code) ?? h.nameSnapshot {
                words.append(name)
            }
        }
        MediaOCR.customWords = Array(NSOrderedSet(array: words)) as? [String]
            ?? Array(words.prefix(80))
        if MediaOCR.customWords.count > 80 {
            MediaOCR.customWords = Array(MediaOCR.customWords.prefix(80))
        }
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
            actualPerDay: todayDueTotal, plannedPerDay: plannedDailyAverage,
            perPeriodTotal: perPeriodTotal, unknownCycleCount: unknownCycleCount,
            limitGap: limitGap, totalAmount: totalAmount,
            totalProfit: totalProfit, holdingsCount: user.holdings.count,
            updatedAt: ISO8601DateFormatter().string(from: Date())))
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 线上旧脚本产物可能缺 history/components/nav_history：缺项用包内副本补，
    /// 避免“更新中”永久显示；线上有的字段仍以线上为准。
    private func mergedWithBundled(_ remote: LimitsData) -> LimitsData {
        guard let url = Bundle.main.url(forResource: "limits", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let bundled = decode(data) else { return remote }
        var out = remote
        if (out.fearGreed?.history?.count ?? 0) < 2 {
            out.fearGreed?.history = bundled.fearGreed?.history
        }
        if (out.fearGreed?.components?.isEmpty ?? true) {
            out.fearGreed?.components = bundled.fearGreed?.components
        }
        for (code, bf) in bundled.funds where (out.funds[code]?.navHistory?.count ?? 0) < 2 {
            if out.funds[code] != nil {
                out.funds[code]?.navHistory = bf.navHistory
            }
        }
        return out
    }
    private func decode(_ data: Data) -> LimitsData? {
        guard var d = try? JSONDecoder().decode(LimitsData.self, from: data) else { return nil }
        for (code, _) in d.funds { d.funds[code]?.code = code }
        return d
    }
    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var cacheURL: URL { docs.appendingPathComponent("limits-cache.json") }
    private var userURL: URL { docs.appendingPathComponent("user-data.json") }

    /// 迁移安全：读旧数据前先留一份带时间戳备份；解码失败不静默清仓——
    /// 原文件保留、报错、且禁止后续 saveUser 覆盖，直到用户导入备份或明确清空。
    func loadUser() {
        guard FileManager.default.fileExists(atPath: userURL.path) else { return }
        guard let data = try? Data(contentsOf: userURL) else {
            userDataLoadFailed = true
            loadError = "用户数据读取失败，原文件已保留"
            return
        }
        if let u = try? JSONDecoder().decode(UserData.self, from: data) {
            if u.schemaVersion < 2 { backupUserFile(data, tag: "pre-migration") }
            user = u
            user.schemaVersion = 2
            userDataLoadFailed = false
        } else {
            backupUserFile(data, tag: "decode-failed")
            userDataLoadFailed = true
            loadError = "用户数据解码失败，原文件已保留，未覆盖"
        }
    }
    private func backupUserFile(_ data: Data, tag: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"; fmt.locale = Locale(identifier: "en_US_POSIX")
        let url = docs.appendingPathComponent("user-data.\(tag)-\(fmt.string(from: Date())).json")
        try? data.write(to: url, options: .atomic)
    }
    func saveUser() {
        guard !userDataLoadFailed else { return }
        user.schemaVersion = 2
        if let data = try? JSONEncoder().encode(user) {
            try? data.write(to: userURL, options: .atomic)
        }
        writeWidgetSnapshot()
    }
    /// 待确认是带时刻的快照：任何金额都可能合法，只记金额+录入时间，不判对错
    func setPending(_ value: Double) {
        user.pending = value
        user.pendingUpdatedAt = ISO8601DateFormatter().string(from: Date())
        saveUser()
    }

    // MARK: - 基金合并（对齐网页版 fundOf）
    func fund(_ code: String) -> Fund {
        let base = FundPool.of(code)
        let snapshotName = user.holdings.first { $0.code == code }?.nameSnapshot
        // 池外且无动态数据：显式 unknown，费率 nil，不冒充暂停/费率0/扣款0
        var f = Fund(code: code,
                     name: base?.name ?? limits?.funds[code]?.name ?? snapshotName
                         ?? FundMatcher.shared.name(of: code) ?? code,
                     mgmt: base?.mgmt, cust: base?.cust, sales: base?.sales,
                     buy: base?.buy, status: base?.status ?? "unknown",
                     limit: base?.limit, alipayLimit: base?.alipayLimit)
        // 天天基金渠道申购快照（全市场）；limits.json 更新鲜时在下面覆盖；
        // 用户 overrides 最后覆盖（手填优先）
        if let pe = purchase?.funds[code] {
            if pe.status != "unknown" { f.status = pe.status; f.limit = pe.limit }
            if let nav = pe.nav, nav > 0 { f.nav = nav; f.navDate = pe.navDate }
            f.purchaseFee = pe.fee
            f.dataSource = "天天基金渠道"
        }
        if let r = limits?.funds[code] {
            if let st = r.status, st != "unknown" {
                f.status = st; f.limit = r.limit
                if base?.status == "failed" && st == "paused" { f.status = "failed" }
            }
            if let nav = r.nav, nav > 0 { f.nav = nav; f.navDate = r.navDate }
            if let hist = r.navHistory, hist.count >= 2 { f.navHistory = hist }
            if let src = r.source { f.dataSource = src }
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
    /// 每期实际扣款（计划金额被限额截断后）；状态未知返回 nil，不当 0
    func perPeriodDeduct(_ h: Holding) -> Double? {
        guard h.hasActivePlan else { return 0 }
        let f = fund(h.code)
        if f.isUnknown { return nil }
        guard let cap = f.cap else { return 0 }
        return min(max(h.plan, 0), cap)
    }
    /// 今日应扣：周期判定今天扣才算；周期未知返回 nil（不知道，不猜每日）
    func todayDeduct(_ h: Holding, on date: Date = Date()) -> Double? {
        guard h.hasActivePlan else { return 0 }
        guard let due = h.cycle.isDue(on: date) else { return nil }
        if !due { return 0 }
        return perPeriodDeduct(h)
    }
    /// 兼容旧调用：每期扣款，未知按 0（新代码用上面两个可选版）
    func deduct(_ h: Holding) -> Double { perPeriodDeduct(h) ?? 0 }

    var totalAmount: Double { user.holdings.reduce(0) { $0 + estAmount($1) } }
    var totalProfit: Double { user.holdings.reduce(0) { $0 + estProfit($1) } }
    /// 口径一：今日应扣合计（只算今天到期且状态已知的）
    var todayDueTotal: Double { user.holdings.reduce(0) { $0 + (todayDeduct($1) ?? 0) } }
    /// 口径二：每期金额合计（不管周期长短，一期总共扣多少）
    var perPeriodTotal: Double { user.holdings.reduce(0) { $0 + (perPeriodDeduct($1) ?? 0) } }
    /// 口径三：折算日均（周/月计划摊到每天；周期未知不计入，另报只数）
    var plannedDailyAverage: Double {
        user.holdings.reduce(0) { acc, h in
            guard h.hasActivePlan, let days = h.cycle.periodDays, days > 0 else { return acc }
            return acc + max(h.plan, 0) / days
        }
    }
    var actualDailyAverage: Double {
        user.holdings.reduce(0) { acc, h in
            guard let days = h.cycle.periodDays, days > 0,
                  let per = perPeriodDeduct(h) else { return acc }
            return acc + per / days
        }
    }
    /// 周期未知的计划只数（日均/今日应扣没算它们，UI 必须标注）
    var unknownCycleCount: Int {
        user.holdings.filter { $0.hasActivePlan && $0.cycle.frequency == .unknown }.count
    }
    /// 状态未知的持仓只数（池外无数据，不当暂停）
    var unknownStatusCount: Int {
        user.holdings.filter { fund($0.code).isUnknown }.count
    }
    /// 计划没截到：只报 planState 明确 unknown 且可申购的；
    /// planState=none（确认无定投）不报，状态未知不报
    var missingPlan: [Holding] {
        user.holdings.filter {
            $0.plan <= 0 && $0.planState == "unknown" && fund($0.code).status == "open"
        }
    }
    /// 每期限额缺口（计划-每期实际，限额截断部分）
    var limitGap: Double {
        user.holdings.reduce(0) { acc, h in
            guard h.hasActivePlan, let per = perPeriodDeduct(h),
                  fund(h.code).cap != nil else { return acc }
            return acc + max(0, h.plan - per)
        }
    }
    /// 每期暂停缺口（整期扣不了的部分；状态未知不算暂停）
    var blockedGap: Double {
        user.holdings.reduce(0) { acc, h in
            guard h.hasActivePlan else { return acc }
            let f = fund(h.code)
            guard !f.isUnknown, f.cap == nil else { return acc }
            return acc + max(0, h.plan)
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
                    : feeLess(a, b)
            }
    }
    var allFundsByFee: [Fund] {
        FundPool.all.map { fund($0.code) }.sorted { a, b in
            (a.annualFee == nil) != (b.annualFee == nil) ? b.annualFee == nil
                : (a.annualFee != b.annualFee ? (a.annualFee ?? 0) < (b.annualFee ?? 0)
                    : ((a.status == "open" ? 0 : 1) != (b.status == "open" ? 0 : 1)
                        ? (a.status == "open" ? 0 : 1) < (b.status == "open" ? 0 : 1)
                        : a.code < b.code))
        }
    }

    /// 费率升序，缺失（nil）排最后，不当 0 排最前
    private func feeLess(_ a: Fund, _ b: Fund) -> Bool {
        switch (a.annualFee, b.annualFee) {
        case let (x?, y?): return x != y ? x < y : a.code < b.code
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a.code < b.code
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


    // MARK: - 主题/申购静态分片（零维护：定时任务生成静态 JSON，App 自己拉）
    private func shardURL(_ name: String) -> URL {
        URL(string: "https://adh1cu.github.io/nasdaq/\(name).json")!
    }
    func loadStaticShards() async {
        // themes：缓存 → 包内 → 线上
        let themesCache = docs.appendingPathComponent("themes-cache.json")
        if themesFile == nil {
            if let data = try? Data(contentsOf: themesCache),
               let f = try? JSONDecoder().decode(ThemesFile.self, from: data) {
                themesFile = f
            } else if let url = Bundle.main.url(forResource: "themes", withExtension: "json"),
                      let data = try? Data(contentsOf: url),
                      let f = try? JSONDecoder().decode(ThemesFile.self, from: data) {
                themesFile = f
            }
        }
        if let data = try? await URLSession.shared.data(from: shardURL("themes")).0,
           let f = try? JSONDecoder().decode(ThemesFile.self, from: data),
           !f.themes.isEmpty {
            themesFile = f
            try? data.write(to: themesCache, options: .atomic)
        }
        // purchase：缓存 → 线上（2.7MB 不进包，拉不到时市场页退回 limits 数据）
        let purchaseCache = docs.appendingPathComponent("purchase-cache.json")
        if purchase == nil,
           let data = try? Data(contentsOf: purchaseCache),
           let f = try? JSONDecoder().decode(PurchaseFile.self, from: data) {
            purchase = f
        }
        if let data = try? await URLSession.shared.data(from: shardURL("purchase")).0,
           let f = try? JSONDecoder().decode(PurchaseFile.self, from: data),
           f.funds.count > 1000 {
            purchase = f
            try? data.write(to: purchaseCache, options: .atomic)
        }
    }

    // MARK: - 市场主题（默认纳指 + 持仓主题自动加入，设置可改）
    var availableThemes: [MarketTheme] {
        MarketThemes.all.filter { themesFile?.themes[$0.id]?.isEmpty == false
            || $0.id == "nasdaq100" }
    }
    func themesOfHolding(_ code: String) -> [String] {
        MarketThemes.all.map(\.id).filter {
            themesFile?.themes[$0]?.contains(code) == true
        }
    }
    /// nil（没在设置里改过）= 纳指100 + 持仓涉及主题；改过就按用户勾选，
    /// 不再自动加（尊重用户取消勾选）。顺序按主题目录。
    var effectiveMarketThemes: [String] {
        let wanted: Set<String>
        if let chosen = user.marketThemes {
            wanted = Set(chosen)
        } else {
            var auto: Set<String> = ["nasdaq100"]
            for h in user.holdings { auto.formUnion(themesOfHolding(h.code)) }
            wanted = auto
        }
        return MarketThemes.all.map(\.id).filter { wanted.contains($0) }
    }
    func themeFunds(_ theme: String) -> [Fund] {
        let codes = themesFile?.themes[theme]
            ?? (theme == "nasdaq100" ? FundPool.all.map(\.code) : [])
        let held = Set(user.holdings.map(\.code))
        return codes.map { fund($0) }.sorted { a, b in
            let ha = held.contains(a.code), hb = held.contains(b.code)
            if ha != hb { return ha }
            let oa = a.status == "open" || a.status == "limited"
            let ob = b.status == "open" || b.status == "limited"
            if oa != ob { return oa }
            return feeLess(a, b)
        }
    }
    /// 目录搜索（记一笔选基金）：持仓优先，其次目录名/代码子串
    func searchFunds(_ query: String, limit: Int = 20) -> [FundCandidate] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [FundCandidate] = []
        var seen: Set<String> = []
        for h in user.holdings {
            let name = fund(h.code).name
            if q.isEmpty || name.contains(q) || h.code.contains(q)
                || (h.nameSnapshot?.contains(q) ?? false) {
                out.append(FundCandidate(code: h.code, name: name, score: 1))
                seen.insert(h.code)
            }
        }
        guard !q.isEmpty, let catalog else { return Array(out.prefix(limit)) }
        for f in catalog.funds where !seen.contains(f.code)
            && (f.name.contains(q) || f.code == q) {
            out.append(FundCandidate(code: f.code, name: f.name, score: 0.9))
            if out.count >= limit { break }
        }
        return out
    }

    // MARK: - 手动记账（加仓/减仓/定投编辑，流水可删可回滚）
    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
    /// 记一笔。返回错误文案，nil=成功。买入/卖出先待确认，净值更新后
    /// confirmPendingTrades 自动换算份额；卖出校验不超持仓（份额口径）。
    func addTrade(code: String, name: String?, kind: String, amount: Double,
                  sellShares: Double?, date: Date) -> String? {
        let day = Self.dayString(date)
        if day > Self.dayString(Date()) { return "日期不能是未来" }
        var trade = TradeRecord(code: code, kind: kind, amount: amount,
                                shares: sellShares, date: day)
        trade.status = "pending"
        trade.sellByShares = sellShares != nil
        trade.createdAt = ISO8601DateFormatter().string(from: Date())
        if kind == "buy" {
            guard amount > 0 else { return "金额要大于 0" }
            if !user.holdings.contains(where: { $0.code == code }) {
                var h = Holding(code: code)
                h.nameSnapshot = name
                h.planState = "none"
                h.firstSeenAt = day
                user.holdings.append(h)
            }
        } else {
            guard let h = user.holdings.first(where: { $0.code == code }) else {
                return "没持有这只，不能卖"
            }
            let heldShares = h.shares ?? 0
            let heldAmount = estAmount(h)
            if let ss = sellShares {
                guard ss > 0 else { return "份额要大于 0" }
                guard heldShares > 0, ss <= heldShares + 0.0001 else {
                    return "卖出份额超过持仓 \(String(format: "%.2f", heldShares)) 份"
                }
                // 金额先按最新净值估，确认时按确认净值回填
                trade.amount = ss * (fund(code).nav ?? (heldShares > 0 ? heldAmount / heldShares : 0))
            } else {
                guard amount > 0 else { return "金额要大于 0" }
                guard amount <= heldAmount + 0.01 else {
                    return "卖出金额超过持仓 \(Fmt.money(heldAmount))"
                }
            }
            // 待确认卖出占用校验：已记待确认卖出不能重复卖同一份
            let pendingSellShares = user.transactions
                .filter { $0.code == code && $0.kind == "sell" && $0.isPending }
                .reduce(0.0) { acc, t in
                    acc + (t.shares ?? ((fund(code).nav ?? 0) > 0 ? t.amount / fund(code).nav! : 0))
                }
            let thisShares = sellShares
                ?? ((fund(code).nav ?? 0) > 0 ? amount / fund(code).nav! : 0)
            if heldShares > 0, pendingSellShares + thisShares > heldShares + 0.0001 {
                return "加上待确认卖出已超过持仓份额"
            }
        }
        user.transactions.append(trade)
        saveUser()
        confirmPendingTrades()   // 净值已覆盖操作日时立刻确认
        return nil
    }

    /// 待确认流水确认：找操作日（含）之后第一个净值换算份额。
    /// 净值还没出（QDII 滞后/周末）就继续待确认，不猜净值。
    func confirmPendingTrades() {
        var changed = false
        for i in user.transactions.indices where user.transactions[i].isPending {
            var t = user.transactions[i]
            guard let hit = navForTrade(code: t.code, onOrAfter: t.date) else { continue }
            guard let hi = user.holdings.firstIndex(where: { $0.code == t.code })
            else { continue }
            var h = user.holdings[hi]
            if h.cost == nil { h.cost = h.amount - h.profit }
            if t.kind == "buy" {
                let gained = t.amount / hit.nav
                t.shares = gained
                t.costDelta = t.amount
                h.shares = (h.shares ?? 0) + gained
                h.cost = (h.cost ?? 0) + t.amount
                h.cum = (h.cum ?? 0) + t.amount
            } else {
                let sold = t.shares ?? (t.amount / hit.nav)
                let heldShares = h.shares ?? 0
                guard heldShares > 0, sold <= heldShares + 0.0001 else { continue }
                let costOut = (h.cost ?? 0) * min(1, sold / heldShares)
                t.shares = sold
                t.amount = sold * hit.nav
                t.costDelta = -costOut
                h.shares = heldShares - sold
                h.cost = (h.cost ?? 0) - costOut
            }
            t.status = "confirmed"
            t.navUsed = hit.nav
            t.navDateUsed = hit.date
            // 金额/收益按最新净值重估，与 estAmount 口径一致
            if let nav = fund(t.code).nav, nav > 0, let sh = h.shares {
                h.amount = sh * nav
            }
            h.profit = h.amount - (h.cost ?? 0)
            user.holdings[hi] = h
            user.transactions[i] = t
            changed = true
        }
        if changed { saveUser(); recordSnapshot() }
    }
    private func navForTrade(code: String, onOrAfter day: String)
        -> (nav: Double, date: String)? {
        let f = fund(code)
        if let hist = f.navHistory,
           let hit = hist.first(where: { $0.date >= day }) {
            return (hit.nav, hit.date)
        }
        if let nav = f.nav, nav > 0, let nd = f.navDate, nd >= day {
            return (nav, nd)
        }
        return nil
    }

    /// 删流水并回滚：待确认直接删；已确认按 costDelta/份额逆向还原。
    func deleteTrade(id: String) {
        guard let idx = user.transactions.firstIndex(where: { $0.id == id })
        else { return }
        let t = user.transactions[idx]
        if !t.isPending, let shares = t.shares,
           let hi = user.holdings.firstIndex(where: { $0.code == t.code }) {
            var h = user.holdings[hi]
            if t.kind == "buy" {
                h.shares = max(0, (h.shares ?? 0) - shares)
                h.cum = max(0, (h.cum ?? 0) - t.amount)
            } else {
                h.shares = (h.shares ?? 0) + shares
            }
            h.cost = max(0, (h.cost ?? 0) - (t.costDelta ?? 0))
            if let nav = fund(t.code).nav, nav > 0, let sh = h.shares {
                h.amount = sh * nav
            }
            h.profit = h.amount - (h.cost ?? 0)
            user.holdings[hi] = h
        }
        user.transactions.remove(at: idx)
        saveUser()
        recordSnapshot()
    }

    /// 定投计划编辑（金额+周期+状态）；plan=0 且 state=none 即无定投
    func updatePlan(code: String, amount: Double, cycle: PlanCycle, state: String) {
        guard let i = user.holdings.firstIndex(where: { $0.code == code })
        else { return }
        user.holdings[i].plan = max(0, amount)
        user.holdings[i].planCycle = cycle
        user.holdings[i].planState = state
        saveUser()
    }

    // MARK: - 每日涨跌汇总（通知用，标注覆盖与净值日）
    struct DailyProfitSummary {
        var gain: Double
        var total: Double
        var covered: Int        // 有净值涨跌数据的持仓只数
        var holdingsCount: Int
        var minNavDate: String
        var maxNavDate: String
        var key: String         // 各只净值日组合键，去重用
    }
    /// 每只取自己最新一段净值涨跌（QDII 滞后就标它的净值日），
    /// 不把不同日期硬凑成“今天”。无历史净值的只不计入覆盖。
    var dailyProfitSummary: DailyProfitSummary? {
        var gain = 0.0, covered = 0
        var dates: [String] = []
        var keyParts: [String] = []
        for h in user.holdings {
            let f = fund(h.code)
            guard let hist = f.navHistory, hist.count >= 2,
                  let last = hist.last else { continue }
            let prev = hist[hist.count - 2]
            let shares: Double
            if let sh = h.shares, sh > 0 { shares = sh }
            else if let nav = f.nav, nav > 0, h.amount > 0 { shares = h.amount / nav }
            else { continue }
            gain += shares * (last.nav - prev.nav)
            covered += 1
            dates.append(last.date)
            keyParts.append("\(h.code):\(last.date)")
        }
        guard covered > 0, let minD = dates.min(), let maxD = dates.max()
        else { return nil }
        return DailyProfitSummary(gain: gain, total: totalAmount,
                                  covered: covered,
                                  holdingsCount: user.holdings.count,
                                  minNavDate: minD, maxNavDate: maxD,
                                  key: keyParts.sorted().joined(separator: ","))
    }
    /// 打开 App/后台刷新后调用：排程或补发每日涨跌通知（逻辑在 DailyProfitAlert）
    func refreshDailyProfitNotification() {
        DailyProfitAlert.refresh(store: self)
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
            user.pendingUpdatedAt = ISO8601DateFormatter().string(from: Date())
            user.overrides = st.overrides ?? [:]
            if let snaps = b.snapshots { user.snapshots = snaps }
        } else if let u = try? JSONDecoder().decode(UserData.self, from: data), !u.holdings.isEmpty {
            user = u
        } else {
            return false
        }
        userDataLoadFailed = false   // 用户主动导入，允许覆盖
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
        userDataLoadFailed = false   // 用户明确清空，允许覆盖
        saveUser()
    }
}
