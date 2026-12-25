import Foundation

/// 逐只容错包装：一只基金字段坏掉只丢这一只，不整份数据失败。
struct Lossy<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct LimitsData: Codable {
    var schemaVersion: Int?
    var updatedAt: String
    var source: String
    var funds: [String: FundInfo]
    var ndx: NdxInfo?
    /// 按主题的指数（nasdaq100/sp500/...），新数据用这个；ndx 是旧字段兼容
    var indices: [String: NdxInfo]?
    var fearGreed: FearGreed?
    var news: [NewsItem]?
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case updatedAt = "updated_at", source, funds, ndx, indices
        case fearGreed = "fear_greed", news
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        let rawFunds = try c.decodeIfPresent([String: Lossy<FundInfo>].self, forKey: .funds) ?? [:]
        funds = rawFunds.compactMapValues { $0.value }
        ndx = try c.decodeIfPresent(NdxInfo.self, forKey: .ndx)
        let rawIdx = try c.decodeIfPresent([String: Lossy<NdxInfo>].self, forKey: .indices)
        indices = rawIdx?.compactMapValues { $0.value }
        fearGreed = try c.decodeIfPresent(FearGreed.self, forKey: .fearGreed)
        news = try c.decodeIfPresent([NewsItem].self, forKey: .news)
    }
    /// 某主题的指数；纳指主题回退旧 ndx 字段
    func index(forTheme theme: String) -> NdxInfo? {
        if let i = indices?[theme] { return i }
        return theme == "nasdaq100" ? ndx : nil
    }
}

struct FundInfo: Codable, Identifiable {
    var id: String { code }
    var code: String = ""
    var name: String?
    var status: String?
    var limit: Double?
    var raw: String?
    var nav: Double?
    var navDate: String?
    var navHistory: [NavPoint]?   // 历史净值 [[日期, 净值]...]，旧数据没有
    var source: String?           // 渠道来源（天天≠支付宝），旧数据没有
    var fetchedAt: String?
    struct NavPoint: Codable, Identifiable {
        var id: String { date }
        var date: String; var nav: Double
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            date = try c.decode(String.self)
            nav = try c.decode(Double.self)
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(date); try c.encode(nav)
        }
    }
    enum CodingKeys: String, CodingKey {
        case name, status, limit, raw, nav, source
        case navDate = "nav_date"
        case navHistory = "nav_history"
        case fetchedAt = "fetched_at"
    }
}

// MARK: - 新分片数据契约（data-pipeline 生成，schema_version=1）
// funds.json 字典周更 / purchase.json 申购快照日更 / themes.json 主题分类。
// 三份都逐只容错；费率缺失为 nil，显示层写“—”，绝不冒充 0。

struct CatalogFund: Codable, Identifiable {
    var id: String { code }
    var code: String; var name: String; var typeIndex: Int
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        code = try c.decode(String.self)
        name = try c.decode(String.self)
        typeIndex = (try? c.decode(Int.self)) ?? -1
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(code); try c.encode(name); try c.encode(typeIndex)
    }
}

struct FundCatalogFile: Codable {
    var schemaVersion: Int?
    var generatedAt: String?
    var source: String?
    var types: [String]
    var funds: [CatalogFund]
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case generatedAt = "generated_at"
        case source, types, funds
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        types = try c.decodeIfPresent([String].self, forKey: .types) ?? []
        let rows = try c.decodeIfPresent([Lossy<CatalogFund>].self, forKey: .funds) ?? []
        funds = rows.compactMap { $0.value }
    }
    func typeName(of fund: CatalogFund) -> String? {
        types.indices.contains(fund.typeIndex) ? types[fund.typeIndex] : nil
    }
}

struct PurchaseEntry: Codable {
    var nav: Double?
    var navDate: String?
    var statusRaw: String?     // 天天渠道原文：开放申购/暂停申购/限大额/场内交易/封闭期/认购期
    var limit: Double?
    var fee: Double?           // 申购费（折后口径以数据源为准）；缺失 nil 不是 0
    enum CodingKeys: String, CodingKey {
        case nav, limit, fee
        case navDate = "nav_date"
        case statusRaw = "status"
    }
    /// 归一状态：open/paused/limited/unknown。认不出就是 unknown，不猜暂停。
    var status: String {
        switch statusRaw {
        case "开放申购": return "open"
        case "限大额": return "limited"
        case "暂停申购", "封闭期", "认购期", "场内交易": return "paused"
        default: return "unknown"
        }
    }
}

struct PurchaseFile: Codable {
    var schemaVersion: Int?
    var generatedAt: String?
    var source: String?
    var funds: [String: PurchaseEntry]
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case generatedAt = "generated_at"
        case source, funds
    }
    init(from decoder: Decoder) throws {
        // 新格式带信封；旧原型是裸字典 {code: entry}，两种都认
        if let c = try? decoder.container(keyedBy: CodingKeys.self),
           c.contains(.funds) {
            schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
            generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt)
            source = try c.decodeIfPresent(String.self, forKey: .source)
            let raw = try c.decodeIfPresent([String: Lossy<PurchaseEntry>].self, forKey: .funds) ?? [:]
            funds = raw.compactMapValues { $0.value }
        } else {
            schemaVersion = nil; generatedAt = nil; source = nil
            let raw = try [String: Lossy<PurchaseEntry>](from: decoder)
            funds = raw.compactMapValues { $0.value }
        }
    }
}

struct ThemesFile: Codable {
    var schemaVersion: Int?
    var generatedAt: String?
    var source: String?
    var themes: [String: [String]]   // themeId -> 基金代码
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case generatedAt = "generated_at"
        case source, themes
    }
    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: CodingKeys.self),
           c.contains(.themes) {
            schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion)
            generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt)
            source = try c.decodeIfPresent(String.self, forKey: .source)
            themes = try c.decodeIfPresent([String: [String]].self, forKey: .themes) ?? [:]
        } else {
            schemaVersion = nil; generatedAt = nil; source = nil
            themes = try [String: [String]](from: decoder)
        }
    }
}

struct NdxInfo: Codable {
    var symbol: String; var date: String; var close: Double
    var ma200: Double; var deviationPct: Double
    var aboveMa200: Bool; var crossed: String?
    var series: [NdxPoint]?
    struct NdxPoint: Codable, Identifiable {
        var id: String { date }
        var date: String; var close: Double; var ma200: Double?
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            date = try c.decode(String.self)
            close = try c.decode(Double.self)
            ma200 = try c.decodeIfPresent(Double.self)
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(date); try c.encode(close); try c.encode(ma200)
        }
    }
    var source: String?
    enum CodingKeys: String, CodingKey {
        case symbol, date, close, ma200, crossed, series, source
        case deviationPct = "deviation_pct"
        case aboveMa200 = "above_ma200"
    }
}

struct FearGreed: Codable {
    var score: Double; var rating: String; var label: String
    var timestamp: String?
    var previousClose: Double?; var previous1Week: Double?; var previous1Month: Double?
    var previous1Year: Double?
    var history: [FGPoint]?          // 近一年日线 [日期, 分数]，旧数据没有
    var components: [FGComponent]?   // 7 个分项，旧数据没有
    var source: String?
    struct FGPoint: Codable, Identifiable {
        var id: String { date }
        var date: String; var score: Double
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            date = try c.decode(String.self)
            score = try c.decode(Double.self)
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(date); try c.encode(score)
        }
    }
    struct FGComponent: Codable, Identifiable {
        var id: String { key }
        var key: String; var name: String
        var score: Double; var rating: String; var label: String
    }
    enum CodingKeys: String, CodingKey {
        case score, rating, label, timestamp, history, components, source
        case previousClose = "previous_close"
        case previous1Week = "previous_1_week"
        case previous1Month = "previous_1_month"
        case previous1Year = "previous_1_year"
    }
}

struct NewsItem: Codable, Identifiable {
    var id: String { url }
    var title: String; var source: String; var publishedAt: String; var url: String
    enum CodingKeys: String, CodingKey {
        case title, source, url
        case publishedAt = "published_at"
    }
}

/// 基金池（费率等静态信息，移植自网页版 POOL；限额/状态/净值以 limits.json 覆盖）
struct PoolFund: Identifiable {
    var id: String { code }
    let code: String; let name: String
    let mgmt: Double; let cust: Double; let sales: Double?; let buy: Double
    let status: String; let limit: Double?
    var alipayLimit: Double? = nil
    var annualFee: Double { ((mgmt + cust + (sales ?? 0)) * 100).rounded() / 100 }
}

enum FundPool {
    static let all: [PoolFund] = [
        .init(code: "270042", name: "广发A", mgmt: 0.80, cust: 0.20, sales: nil, buy: 0.13, status: "open", limit: 5),
        .init(code: "006479", name: "广发C", mgmt: 0.80, cust: 0.20, sales: 0.20, buy: 0, status: "open", limit: 5),
        .init(code: "040046", name: "华安A", mgmt: 0.60, cust: 0.20, sales: nil, buy: 0.12, status: "paused", limit: nil),
        .init(code: "014978", name: "华安C", mgmt: 0.60, cust: 0.20, sales: 0.20, buy: 0, status: "paused", limit: nil),
        .init(code: "160213", name: "国泰", mgmt: 0.80, cust: 0.20, sales: nil, buy: 0.15, status: "open", limit: 10),
        .init(code: "016452", name: "南方A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.12, status: "open", limit: 10),
        .init(code: "016453", name: "南方C", mgmt: 0.50, cust: 0.15, sales: 0.10, buy: 0, status: "open", limit: 10),
        // 天天口径暂停申购，但支付宝限额 1 元/日仍扣款
        .init(code: "019172", name: "摩根A", mgmt: 0.50, cust: 0.10, sales: nil, buy: 0.12, status: "open", limit: 1, alipayLimit: 1),
        .init(code: "019173", name: "摩根C", mgmt: 0.50, cust: 0.10, sales: 0.30, buy: 0, status: "paused", limit: nil),
        .init(code: "019736", name: "宝盈A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.12, status: "open", limit: 10),
        .init(code: "019737", name: "宝盈C", mgmt: 0.50, cust: 0.15, sales: 0.25, buy: 0, status: "open", limit: 10),
        .init(code: "000834", name: "大成A", mgmt: 0.80, cust: 0.20, sales: nil, buy: 0.12, status: "open", limit: 5),
        .init(code: "008971", name: "大成C", mgmt: 0.80, cust: 0.20, sales: 0.30, buy: 0, status: "open", limit: 5),
        .init(code: "015299", name: "华夏A", mgmt: 0.60, cust: 0.20, sales: nil, buy: 0.12, status: "paused", limit: nil),
        .init(code: "015300", name: "华夏C", mgmt: 0.60, cust: 0.20, sales: 0.30, buy: 0, status: "paused", limit: nil),
        .init(code: "161130", name: "易方达A", mgmt: 0.50, cust: 0.10, sales: nil, buy: 0.12, status: "paused", limit: nil),
        .init(code: "012870", name: "易方达C", mgmt: 0.50, cust: 0.10, sales: 0.30, buy: 0, status: "paused", limit: nil),
        .init(code: "019547", name: "招商A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.12, status: "paused", limit: nil),
        .init(code: "019548", name: "招商C", mgmt: 0.50, cust: 0.15, sales: 0.40, buy: 0, status: "paused", limit: nil),
        .init(code: "016532", name: "嘉实A", mgmt: 0.50, cust: 0.10, sales: nil, buy: 0.10, status: "paused", limit: nil),
        .init(code: "016533", name: "嘉实C", mgmt: 0.50, cust: 0.10, sales: 0.25, buy: 0, status: "paused", limit: nil),
        .init(code: "018966", name: "汇添富A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.12, status: "paused", limit: nil),
        .init(code: "018967", name: "汇添富C", mgmt: 0.50, cust: 0.15, sales: 0.40, buy: 0, status: "paused", limit: nil),
        .init(code: "539001", name: "建信A", mgmt: 0.80, cust: 0.20, sales: nil, buy: 0.12, status: "open", limit: 10),
        .init(code: "012752", name: "建信C", mgmt: 0.80, cust: 0.20, sales: 0.30, buy: 0, status: "open", limit: 10),
        .init(code: "016055", name: "博时A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.10, status: "paused", limit: nil),
        .init(code: "016057", name: "博时C", mgmt: 0.50, cust: 0.15, sales: 0.30, buy: 0, status: "paused", limit: nil),
        .init(code: "018043", name: "天弘A", mgmt: 0.50, cust: 0.10, sales: nil, buy: 0.10, status: "paused", limit: nil),
        .init(code: "018044", name: "天弘C", mgmt: 0.50, cust: 0.10, sales: 0.20, buy: 0, status: "paused", limit: nil),
        .init(code: "019441", name: "万家A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.10, status: "open", limit: 5),
        .init(code: "019442", name: "万家C", mgmt: 0.50, cust: 0.15, sales: 0.20, buy: 0, status: "open", limit: 5),
        .init(code: "019524", name: "华泰柏瑞A", mgmt: 0.50, cust: 0.15, sales: nil, buy: 0.12, status: "open", limit: 5),
        .init(code: "019525", name: "华泰柏瑞C", mgmt: 0.50, cust: 0.15, sales: 0.25, buy: 0, status: "open", limit: 5),
    ]
    static func of(_ code: String) -> PoolFund? { all.first { $0.code == code } }
}

/// 合并后的基金视图：池内静态信息 + limits.json 动态覆盖 + 用户 overrides
struct Fund: Identifiable {
    var id: String { code }
    var code: String; var name: String
    // 费率缺失为 nil（池外基金没有费率数据），显示“—”，不能冒充 0
    var mgmt: Double?; var cust: Double?; var sales: Double?; var buy: Double?
    var status: String; var limit: Double?   // status: open/paused/limited/failed/unknown
    var alipayLimit: Double?
    var nav: Double?; var navDate: String?
    var navHistory: [FundInfo.NavPoint]?
    var purchaseFee: Double? = nil      // 申购费（天天渠道快照）；缺失 nil 显示“—”
    var dataSource: String? = nil       // 限额/状态渠道来源标注（天天≠支付宝）
    var annualFee: Double? {
        guard let mgmt, let cust else { return nil }
        return ((mgmt + cust + (sales ?? 0)) * 100).rounded() / 100
    }
    /// 池外且无动态数据：状态未知，不当暂停、不当费率 0、不当扣款 0
    var isUnknown: Bool { status == "unknown" }
    /// 支付宝实际限额覆盖（天天暂停但支付宝仍小额扣款）
    var alipayCap: Double? {
        if status == "open" || status == "limited" { return nil }
        if let a = alipayLimit { return a > 0 ? a : nil }
        if let l = limit, l > 0 { return l }
        return nil
    }
    /// 单日实际扣款上限；nil = 不扣款或未知（用 isUnknown 区分）
    var cap: Double? {
        if isUnknown { return nil }
        if status == "open" || status == "limited" { return limit ?? .infinity }
        return alipayCap
    }
}

struct FundOverride: Codable {
    var status: String?
    var limit: Double?
    var alipayLimit: Double?
}

/// 定投周期。unknown 是显式状态：新导入没认出周期就是 unknown，
/// 绝不默认每日（老用户旧数据迁移才默认每日，见 Holding 解码）。
struct PlanCycle: Codable, Equatable {
    enum Frequency: String, Codable { case daily, weekly, monthly, unknown }
    var frequency: Frequency = .unknown
    var interval: Int = 1        // 每 N 天/周/月
    var weekday: Int?            // weekly：1=周日…7=周六（Calendar 口径）
    var dayOfMonth: Int?         // monthly：每月几号
    static let daily = PlanCycle(frequency: .daily, interval: 1)
    static let unknown = PlanCycle(frequency: .unknown, interval: 1)
    /// 一期折合天数；unknown 返回 nil（不参与日均计算）
    var periodDays: Double? {
        let n = Double(max(interval, 1))
        switch frequency {
        case .daily: return n
        case .weekly: return 7 * n
        case .monthly: return 30.44 * n
        case .unknown: return nil
        }
    }
    /// 今天是否扣款日；unknown/信息不足返回 nil（不知道，不猜）
    func isDue(on date: Date, calendar: Calendar = .current) -> Bool? {
        switch frequency {
        case .daily: return true   // 交易日判断由调用方/限额状态承担，此处只答周期
        case .weekly:
            guard let weekday else { return nil }
            return calendar.component(.weekday, from: date) == weekday
        case .monthly:
            guard let dayOfMonth else { return nil }
            return calendar.component(.day, from: date) == dayOfMonth
        case .unknown: return nil
        }
    }
}

/// 手动加减仓流水（手动记账为主，录屏校准只对齐份额不改流水）
struct TradeRecord: Codable, Identifiable {
    var id: String = UUID().uuidString
    var code: String
    var kind: String             // buy / sell
    var amount: Double           // 金额（正数，方向看 kind；卖出按份额时确认后回填）
    var shares: Double?          // 份额：卖出按份额时记账即填；买入确认后填
    var date: String             // yyyy-MM-dd 操作日
    var source: String = "manual"  // manual / import
    var note: String?
    var createdAt: String?       // ISO8601 记账时刻
    var status: String? = nil    // pending / confirmed；旧数据 nil 按 confirmed
    var sellByShares: Bool? = nil      // 卖出按份额（true）还是按金额（false/nil）
    var navUsed: Double? = nil         // 确认所用净值
    var navDateUsed: String? = nil     // 确认净值日期
    var costDelta: Double? = nil       // 确认时成本变动（买入 +金额 / 卖出 -结转成本），删除回滚用
    var isPending: Bool { status == "pending" }
}

/// 市场主题目录（与 data-pipeline themes.json 的 themeId 对齐）
struct MarketTheme: Identifiable {
    var id: String; var name: String; var isUS: Bool
}
enum MarketThemes {
    static let all: [MarketTheme] = [
        .init(id: "nasdaq100", name: "纳指100", isUS: true),
        .init(id: "sp500", name: "标普500", isUS: true),
        .init(id: "dividend_lowvol", name: "红利低波", isUS: false),
        .init(id: "semiconductor", name: "半导体", isUS: false),
        .init(id: "nikkei225", name: "日经225", isUS: false),
        .init(id: "gold", name: "黄金/贵金属", isUS: false),
        .init(id: "aerospace", name: "航空航天", isUS: false),
    ]
    static func name(_ id: String) -> String {
        all.first { $0.id == id }?.name ?? id
    }
    static func isUS(_ id: String) -> Bool {
        all.first { $0.id == id }?.isUS ?? false
    }
}

/// 用户持仓，字段对齐网页版备份（plan/periods/cum），缺字段容错解码。
/// plan 是每期金额；周期在 planCycle。旧数据无周期且 plan>0 → 迁移为每日
/// （老版本只有每日定投，这个默认只对旧数据成立）。
struct Holding: Codable, Identifiable {
    var id: String { code }
    var code: String
    var nameSnapshot: String?    // 导入时基金名快照（池外基金消歧/改名兜底）
    var amount: Double = 0
    var profit: Double = 0
    var cost: Double?
    var shares: Double?
    var plan: Double = 0
    var planCycle: PlanCycle?
    var planState: String?       // active/paused/none/unknown；旧数据按 plan 推
    var periods: Int?
    var cum: Double?
    var note: String = ""
    var firstSeenAt: String?   // 首次导入日期（算投了多久），旧数据没有
    enum CodingKeys: String, CodingKey {
        case code, nameSnapshot, amount, profit, cost, shares, plan, planCycle, planState
        case periods, cum, note, firstSeenAt
    }
    init(code: String) { self.code = code }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        nameSnapshot = try c.decodeIfPresent(String.self, forKey: .nameSnapshot)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        profit = try c.decodeIfPresent(Double.self, forKey: .profit) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost)
        shares = try c.decodeIfPresent(Double.self, forKey: .shares)
        plan = try c.decodeIfPresent(Double.self, forKey: .plan) ?? 0
        planCycle = try c.decodeIfPresent(PlanCycle.self, forKey: .planCycle)
        planState = try c.decodeIfPresent(String.self, forKey: .planState)
        periods = try c.decodeIfPresent(Int.self, forKey: .periods)
        cum = try c.decodeIfPresent(Double.self, forKey: .cum)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        firstSeenAt = try c.decodeIfPresent(String.self, forKey: .firstSeenAt)
        // 旧数据迁移：无周期字段 = 老版本每日定投；plan=0 是没截到还是没计划
        // 旧数据分不清，标 unknown 不标 none（不误报、也不假装知道）
        if planCycle == nil, plan > 0 { planCycle = .daily }
        if planState == nil { planState = plan > 0 ? "active" : "unknown" }
    }
    /// 有效周期：没设就是 unknown，调用方不许当每日
    var cycle: PlanCycle { planCycle ?? .unknown }
    var hasActivePlan: Bool { plan > 0 && planState != "paused" && planState != "none" }
}

struct Snapshot: Codable, Identifiable {
    var id: String { d }
    var d: String; var total: Double; var profit: Double
}

struct UserData: Codable {
    var schemaVersion: Int = 2
    var holdings: [Holding] = []
    var transactions: [TradeRecord] = []   // 手动加减仓流水
    var pending: Double = 0            // 买入待确认快照（金额本身任何值都可能合法）
    var pendingUpdatedAt: String?      // 待确认录入时刻 ISO8601，旧数据没有
    var marketThemes: [String]?        // 市场页展示主题；nil=默认纳指+持仓主题
    var dailyProfitAlertsEnabled: Bool = false  // 每日涨跌本地通知（与限额通知分开）
    var dailyProfitHideAmount: Bool = false     // 通知隐藏金额（锁屏隐私）
    var lastDailyProfitKey: String?             // 已发通知的净值组合键（去重）
    var overrides: [String: FundOverride] = [:]
    var snapshots: [Snapshot] = []
    var lastCalibratedAt: String?
    var upDownIntl: Bool = false       // false=红涨绿跌（默认），true=绿涨红跌
    var chartMode: String = "portfolio"
    // 主题（对齐网页版）：预设 system/a 高级黑/b 暖米白/c 冷灰蓝；
    // 自定义强调色 #rrggbb（nil=跟随预设）与底色纹理 ""纯色/mist 雾面/matte 哑光，
    // 选预设时清掉自定义两项，涨跌颜色不清。旧数据缺字段走默认值，不丢持仓。
    var themePreset: String = "system"
    var themeAccentHex: String?
    var themeTexture: String = ""
    var limitAlertsEnabled: Bool = true   // 限额变化本地推送
    var importGuideEnabled: Bool = true   // 灵动岛导入引导
    enum CodingKeys: String, CodingKey {
        case schemaVersion, holdings, transactions, pending, pendingUpdatedAt, marketThemes
        case dailyProfitAlertsEnabled, dailyProfitHideAmount, lastDailyProfitKey
        case overrides, snapshots, lastCalibratedAt, upDownIntl, chartMode
        case themePreset, themeAccentHex, themeTexture
        case limitAlertsEnabled, importGuideEnabled
    }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        // 持仓逐只容错：一只坏不整份失败（坏的那只丢弃，其余保住）
        let rawHoldings = try c.decodeIfPresent([Lossy<Holding>].self, forKey: .holdings) ?? []
        holdings = rawHoldings.compactMap { $0.value }
        let rawTrades = try c.decodeIfPresent([Lossy<TradeRecord>].self, forKey: .transactions) ?? []
        transactions = rawTrades.compactMap { $0.value }
        pending = try c.decodeIfPresent(Double.self, forKey: .pending) ?? 0
        pendingUpdatedAt = try c.decodeIfPresent(String.self, forKey: .pendingUpdatedAt)
        marketThemes = try c.decodeIfPresent([String].self, forKey: .marketThemes)
        dailyProfitAlertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .dailyProfitAlertsEnabled) ?? false
        dailyProfitHideAmount = try c.decodeIfPresent(Bool.self, forKey: .dailyProfitHideAmount) ?? false
        lastDailyProfitKey = try c.decodeIfPresent(String.self, forKey: .lastDailyProfitKey)
        overrides = try c.decodeIfPresent([String: FundOverride].self, forKey: .overrides) ?? [:]
        snapshots = try c.decodeIfPresent([Snapshot].self, forKey: .snapshots) ?? []
        lastCalibratedAt = try c.decodeIfPresent(String.self, forKey: .lastCalibratedAt)
        upDownIntl = try c.decodeIfPresent(Bool.self, forKey: .upDownIntl) ?? false
        chartMode = try c.decodeIfPresent(String.self, forKey: .chartMode) ?? "portfolio"
        let preset = try c.decodeIfPresent(String.self, forKey: .themePreset) ?? "system"
        themePreset = ["system", "a", "b", "c"].contains(preset) ? preset : "system"
        themeAccentHex = Self.validHex(try c.decodeIfPresent(String.self, forKey: .themeAccentHex))
        let texture = try c.decodeIfPresent(String.self, forKey: .themeTexture) ?? ""
        themeTexture = ["", "mist", "matte"].contains(texture) ? texture : ""
        limitAlertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .limitAlertsEnabled) ?? true
        importGuideEnabled = try c.decodeIfPresent(Bool.self, forKey: .importGuideEnabled) ?? true
    }
    /// 只接受 #rrggbb，坏值当没设（回预设强调色），不让整份用户数据解码失败
    static func validHex(_ raw: String?) -> String? {
        guard let raw, raw.count == 7, raw.hasPrefix("#"),
              raw.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return raw.lowercased()
    }
}

/// 网页版备份格式：{app, version, exportedAt, state:{pending,overrides,holdings}, snapshots}
struct WebBackup: Codable {
    var app: String?
    var version: Int?
    var exportedAt: String?
    var state: WebState?
    var snapshots: [Snapshot]?
    struct WebState: Codable {
        var pending: Double?
        var overrides: [String: FundOverride]?
        var holdings: [Holding]
    }
}
