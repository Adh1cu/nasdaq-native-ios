import Foundation

struct LimitsData: Codable {
    var updatedAt: String
    var source: String
    var funds: [String: FundInfo]
    var ndx: NdxInfo?
    var fearGreed: FearGreed?
    var news: [NewsItem]?
    enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at", source, funds, ndx
        case fearGreed = "fear_greed", news
    }
}

struct FundInfo: Codable, Identifiable {
    var id: String { code }
    var code: String = ""
    var name: String
    var status: String
    var limit: Double?
    var raw: String?
    var nav: Double?
    var navDate: String?
    var navHistory: [NavPoint]?   // 历史净值 [[日期, 净值]...]，旧数据没有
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
        case name, status, limit, raw, nav
        case navDate = "nav_date"
        case navHistory = "nav_history"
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
    var mgmt: Double; var cust: Double; var sales: Double?; var buy: Double
    var status: String; var limit: Double?
    var alipayLimit: Double?
    var nav: Double?; var navDate: String?
    var navHistory: [FundInfo.NavPoint]?
    var annualFee: Double { ((mgmt + cust + (sales ?? 0)) * 100).rounded() / 100 }
    /// 支付宝实际限额覆盖（天天暂停但支付宝仍小额扣款）
    var alipayCap: Double? {
        if status == "open" { return nil }
        if let a = alipayLimit { return a > 0 ? a : nil }
        if let l = limit, l > 0 { return l }
        return nil
    }
    /// 单日实际扣款上限；nil = 不扣款
    var cap: Double? { status == "open" ? (limit ?? .infinity) : alipayCap }
}

struct FundOverride: Codable {
    var status: String?
    var limit: Double?
    var alipayLimit: Double?
}

/// 用户持仓，字段对齐网页版备份（plan/periods/cum），缺字段容错解码
struct Holding: Codable, Identifiable {
    var id: String { code }
    var code: String
    var amount: Double = 0
    var profit: Double = 0
    var cost: Double?
    var shares: Double?
    var plan: Double = 0
    var periods: Int?
    var cum: Double?
    var note: String = ""
    var firstSeenAt: String?   // 首次导入日期（算投了多久），旧数据没有
    enum CodingKeys: String, CodingKey { case code, amount, profit, cost, shares, plan, periods, cum, note, firstSeenAt }
    init(code: String) { self.code = code }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0
        profit = try c.decodeIfPresent(Double.self, forKey: .profit) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost)
        shares = try c.decodeIfPresent(Double.self, forKey: .shares)
        plan = try c.decodeIfPresent(Double.self, forKey: .plan) ?? 0
        periods = try c.decodeIfPresent(Int.self, forKey: .periods)
        cum = try c.decodeIfPresent(Double.self, forKey: .cum)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        firstSeenAt = try c.decodeIfPresent(String.self, forKey: .firstSeenAt)
    }
}

struct Snapshot: Codable, Identifiable {
    var id: String { d }
    var d: String; var total: Double; var profit: Double
}

struct UserData: Codable {
    var holdings: [Holding] = []
    var pending: Double = 0            // 买入待确认，手动填（唯一手动项）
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
        case holdings, pending, overrides, snapshots, lastCalibratedAt, upDownIntl, chartMode
        case themePreset, themeAccentHex, themeTexture
        case limitAlertsEnabled, importGuideEnabled
    }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        holdings = try c.decodeIfPresent([Holding].self, forKey: .holdings) ?? []
        pending = try c.decodeIfPresent(Double.self, forKey: .pending) ?? 0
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
