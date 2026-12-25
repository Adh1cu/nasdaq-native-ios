import Foundation

/// OCR 解析：逐项移植网页版 public/index.html 的 parsePass/voteField/merge/validate。
/// 输入为 Vision 词框（归一化坐标，原点左上）；多图/多帧/多路结果按字段投票合并。
/// 与网页版两处差异（回归 7 张原图时发现，单路即 42/42 可见字段）：
/// 1. fixNumToken 允许千分位点误认的 "4.274.76"（原正则多点直接判废）；
/// 2. 累计定投的误认字表补「标」（原图 OCR 出「标计定投」）。
/// 2026-12-25 真机截图只认国泰：Vision 把 (QDII)A 的括号读成全角（），
/// 份额类正则只认半角 )，A/C 全断、无份额类的国泰独活。本地用用户 8 张
/// 截图模拟全角括号复现（现逻辑 1/9），修法按折行拼接方案：clean 先做
/// 全角归一化，matchFundLine 先拼折行基金名再匹配（模拟修后持仓 9/9）。

struct OCRWord {
    var text: String
    var confidence: Double          // 0...100
    var x0: Double; var y0: Double; var x1: Double; var y1: Double
}

struct ParsedField {
    var value: Double
    var confidence: Int
    var flag: String = ""           // "" / "warn" / "bad"
    var why: String = ""
    var inferred: Bool = false
    var bbox: (x0: Double, y0: Double, x1: Double, y1: Double)?
}

struct ParsedHolding { var amount: ParsedField?; var profit: ParsedField? }
struct ParsedPlan {
    var plan: ParsedField?; var periods: ParsedField?; var cum: ParsedField?
    var cycle: PlanCycle?      // 周期文本认出的；nil=没认出，确认页让用户选，不默认每日
    var state: String?         // active / paused（计划块里读到已暂停）
}

/// 没认准的基金行：保留原文 + 候选 + 该行字段，确认页让用户点选，
/// 不静默消失、不猜代码。用户点选后字段并入对应代码。
struct UnmatchedFund: Identifiable {
    var id: String { rawName }
    var rawName: String
    var candidates: [FundCandidate] = []
    var holding: ParsedHolding?
    var plan: ParsedPlan?
}

struct ParseResult {
    var holdings: [String: ParsedHolding] = [:]
    var plans: [String: ParsedPlan] = [:]
    var pending: ParsedField?
    var total: ParsedField?
    /// 计划页页眉锚点：进行中(N)+已暂停(M)。计划没有总金额可对账，
    /// 整只被拼接吞掉且其余字段干净时，靠它才知道少了（2026-12-25 鲁棒性）
    var expectedPlans: Int?
    var unmatched: [UnmatchedFund] = []
    var isEmpty: Bool { holdings.isEmpty && plans.isEmpty && unmatched.isEmpty }
}

enum OCRKind { case holdings, plans }

enum OCRParser {
    /// Vision customWords 基础词（基金名由 AppStore 按持仓动态注入，见 MediaOCR）
    static let baseCustomWords = ["纳斯达克", "纳指", "QDII", "定投", "累计定投",
                                  "买入金额", "已投", "买入待确认", "总金额",
                                  "红利低波", "半导体", "日经", "黄金", "航空航天",
                                  "每周", "每月", "每日"]

    // MARK: - 文本清洗与数字纠错（对齐 ocrClean / fixNumToken）
    static func clean(_ s: String) -> String {
        var t = s.filter { !$0.isWhitespace }
        // 全角归一化：数字/字母/括号。Vision 中文环境常把 (QDII)A 读成
        // （QDII）A，不归一化份额类正则 QDII\)?([AC]) 必然断裂
        t = String(t.map { ch -> Character in
            if let v = ch.unicodeScalars.first {
                if v.value >= 0xFF10, v.value <= 0xFF19 {   // ０-９
                    return Character(UnicodeScalar(v.value - 65248)!)
                }
                if v.value >= 0xFF21, v.value <= 0xFF3A {   // Ａ-Ｚ
                    return Character(UnicodeScalar(v.value - 65248)!)
                }
                if v.value >= 0xFF41, v.value <= 0xFF5A {   // ａ-ｚ
                    return Character(UnicodeScalar(v.value - 65248)!)
                }
            }
            switch ch {
            case "（": return "("
            case "）": return ")"
            case "【": return "["
            case "】": return "]"
            default: return ch
            }
        })
        // dsh-my-funds(MIT) 容错表移植：全角标点补全 ．％− 与不换行空格
        t = t.replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: "．", with: ".")
            .replacingOccurrences(of: "％", with: "%")
            .replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
        for dash in ["－", "—", "–", "\u{2212}"] { t = t.replacingOccurrences(of: dash, with: "-") }
        t = regexReplace(t, "Q[DO0][I1lJND]{1,3}", "QDII", caseInsensitive: true)
        t = t.replacingOccurrences(of: "QDII))", with: "QDII)")
        return t
    }

    struct NumToken { var v: Double; var pct: Bool; var dec: Int; }

    /// dsh repairSigns 移植：Vision 把负号读成中点类字符（·18·97 = -18.97），
    /// 行首中点=负号，其余夹在数字间的中点=小数点。
    static func repairSigns(_ raw: String) -> String {
        var s = raw
        s = regexReplace(s, "^[·・‧∙•](?=[\\dOolISBZGL|!])", "-")
        s = regexReplace(s, "(\\d)[·・‧∙•](?=\\d)", "$1.")
        return s
    }

    static func fixNumToken(_ raw: String) -> NumToken? {
        var s = repairSigns(raw)
        s = regexReplace(s, "^[^\\d+\\-一十OolISBZGL|!]+", "")
        s = regexReplace(s, "[^\\d.,:;+\\-%]+$", "")
        guard s.contains(where: { $0.isNumber }) else { return nil }
        let pct = s.contains("%")
        s = s.replacingOccurrences(of: "%", with: "")
        s = regexReplace(s, "一(?=\\d)", "-")
        s = regexReplace(s, "十(?=\\d)", "+")
        // dsh digitFix 移植：补 Z→2/G→6/L/|/!→1，小写 o 应为 0（原写 1 是错的）
        if regexMatch(s, "^[\\dOolISBZGL|!.,:;+\\-]+$") != nil {
            s = s.replacingOccurrences(of: "O", with: "0")
                .replacingOccurrences(of: "o", with: "0")
                .replacingOccurrences(of: "l", with: "1")
                .replacingOccurrences(of: "I", with: "1")
                .replacingOccurrences(of: "L", with: "1")
                .replacingOccurrences(of: "|", with: "1")
                .replacingOccurrences(of: "!", with: "1")
                .replacingOccurrences(of: "S", with: "5")
                .replacingOccurrences(of: "B", with: "8")
                .replacingOccurrences(of: "Z", with: "2")
                .replacingOccurrences(of: "G", with: "6")
                .replacingOccurrences(of: "D", with: "0")
        }
        s = regexReplace(s, "(\\d)[:;](\\d)", "$1.$2")
        if regexMatch(s, "^40\\.\\d{2}$") != nil { s = "+0" + String(s.dropFirst(2)) }
        guard regexMatch(s, "^[+-]?[\\d,.]+$") != nil else { return nil }
        var v = s
        // 逗号歧义（dsh）：后跟 3 位=千分位删掉，后跟 2 位且无点=小数点
        // （1,234→1234；4,28→4.28，原逻辑一律删逗号会把 4,28 读成 428）
        v = regexReplace(v, ",(?=\\d{3}([,.]|$))", "")
        v = v.replacingOccurrences(of: ",", with: ".")
        if v.filter({ $0 == "." }).count > 1 {
            v = regexReplace(v, "\\.(?=\\d{3}\\.)", "")
        }
        // 多点兜底（dsh assetNumber）：仍多点时只保留最后一个为小数点
        if v.filter({ $0 == "." }).count > 1, let last = v.lastIndex(of: ".") {
            v = v.replacingOccurrences(of: ".", with: "", range: v.startIndex..<last)
        }
        guard let n = Double(v), n.isFinite else { return nil }
        let dec = v.split(separator: ".", omittingEmptySubsequences: false)
        return NumToken(v: n, pct: pct, dec: dec.count > 1 ? dec[1].count : 0)
    }

    // MARK: - 行分组（对齐 groupLines）
    struct Line {
        var words: [OCRWord]
        var yc: Double
        var h: Double
        var text: String
        var conf: Int
    }

    static func groupLines(_ words: [OCRWord]) -> [Line] {
        let ws = words.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { a, b in
                let ya = (a.y0 + a.y1) / 2, yb = (b.y0 + b.y1) / 2
                return ya != yb ? ya < yb : a.x0 < b.x0
            }
        var lines: [Line] = []
        for w in ws {
            let yc = (w.y0 + w.y1) / 2
            let h = max(0.001, w.y1 - w.y0)
            if var last = lines.last, abs(yc - last.yc) < max(last.h, h) * 0.55 {
                last.words.append(w)
                last.yc = (last.yc * Double(last.words.count - 1) + yc) / Double(last.words.count)
                last.h = max(last.h, h)
                lines[lines.count - 1] = last
            } else {
                lines.append(Line(words: [w], yc: yc, h: h, text: "", conf: 60))
            }
        }
        for i in lines.indices {
            lines[i].words.sort { $0.x0 < $1.x0 }
            lines[i].text = clean(lines[i].words.map(\.text).joined())
            let avg = lines[i].words.reduce(0.0) { $0 + $1.confidence } / Double(lines[i].words.count)
            lines[i].conf = Int(avg.rounded())
        }
        return lines
    }

    // MARK: - 基金行匹配（目录驱动，见 FundMatcher）
    /// 不是基金名的行（页眉/标签/入口），不进匹配，免得污染未匹配名单
    private static let nonFundLabels = [
        "财富号", "恢复申购", "产品提醒", "总金额", "总资产", "待确认", "买入待确认",
        "累计定投", "买入金额", "已投", "进行中", "已暂停", "定投管理", "买卖计划",
        "我的持有", "持有收益", "昨日收益", "累计收益", "基金", "全部", "定投",
        "付款方式", "下次扣款", "扣款日期", "交易记录", "收益明细",
    ]

    /// 一行左半区的文本（基金名通常在左，金额在右）
    private static func leftText(_ line: Line, maxX: Double = 0.62) -> String {
        clean(line.words.filter { $0.x0 < maxX }.map(\.text).joined())
    }

    private static func looksLikeFundName(_ text: String) -> Bool {
        guard text.count >= 6 else { return false }
        guard text.contains(where: { $0.unicodeScalars.first.map {
            (0x4E00...0x9FFF).contains(Int($0.value)) } ?? false }) else { return false }
        if nonFundLabels.contains(where: {
            text == $0 || ($0.count >= 3 && text.hasPrefix($0)) }) {
            return false
        }
        // 纯数字/百分比行不是基金名
        if regexMatch(text, "^[+\\-]?[\\d,.%]+$") != nil { return false }
        return true
    }

    /// 折行拼接 + 目录匹配：本行左半区与「本行+下一行左半区」两种拼法都试，
    /// 取分高者（长名折两行：摩根纳斯达克100指数 / (QDII)C）。
    /// 下一行是财富号分隔行/定投角标/纯数值时不拼，不跨卡片。
    static func matchFundLine(_ lines: [Line], _ i: Int) -> FundMatchResult? {
        let cur = leftText(lines[i])
        guard looksLikeFundName(cur) else { return nil }
        var variants = [cur]
        if i + 1 < lines.count {
            let next = lines[i + 1]
            if regexMatch(next.text, "财富号|恢复申购|产品提醒") == nil {
                let left = leftText(next, maxX: 0.40)
                if !left.isEmpty, left != "定投",
                   regexMatch(left, "^[+\\-]?[\\d,.%]+$") == nil {
                    variants.append(cur + left)
                }
            }
        }
        var best: FundMatchResult?
        for v in variants {
            let r = FundMatcher.shared.match(v)
            if best == nil || r.topScore > best!.topScore { best = r }
            if r.isConfident { break }
        }
        return best
    }

    /// 定投周期文本：每日/每周X/每两周X/每月X号/每X天/每X个月。
    /// 认不出返回 nil（确认页让用户选），绝不默认每日。
    static func parseCycle(_ block: String) -> PlanCycle? {
        let weekdayMap: [String: Int] = ["日": 1, "天": 1, "一": 2, "二": 3,
                                         "三": 4, "四": 5, "五": 6, "六": 7]
        if let g = regexGroups(block, "每(两|二|2)周[星期]?(.)")?.last,
           let wd = weekdayMap[g] {
            return PlanCycle(frequency: .weekly, interval: 2, weekday: wd)
        }
        if regexMatch(block, "每两周|每二周") != nil {
            return PlanCycle(frequency: .weekly, interval: 2)
        }
        if let g = regexGroups(block, "每周[星期]?(.)")?.first,
           let wd = weekdayMap[g] {
            return PlanCycle(frequency: .weekly, interval: 1, weekday: wd)
        }
        if let g = regexGroups(block, "每(\\d+)周")?.first, let n = Int(g), n > 0 {
            return PlanCycle(frequency: .weekly, interval: n)
        }
        if regexMatch(block, "每周|周定投") != nil {
            return PlanCycle(frequency: .weekly, interval: 1)
        }
        if let g = regexGroups(block, "每月(\\d{1,2})[号日]")?.first,
           let d = Int(g), (1...31).contains(d) {
            return PlanCycle(frequency: .monthly, interval: 1, dayOfMonth: d)
        }
        if let g = regexGroups(block, "每(\\d+)个月")?.first, let n = Int(g), n > 0 {
            return PlanCycle(frequency: .monthly, interval: n)
        }
        if regexMatch(block, "每月|月定投") != nil {
            return PlanCycle(frequency: .monthly, interval: 1)
        }
        if let g = regexGroups(block, "每(\\d+)天")?.first, let n = Int(g), n > 0 {
            return PlanCycle(frequency: .daily, interval: n)
        }
        if regexMatch(block, "每日|每天|日定投|每个交易日") != nil {
            return PlanCycle(frequency: .daily, interval: 1)
        }
        return nil
    }

    struct LineNum {
        var v: Double; var c: Double; var x: Double
        var bbox: (x0: Double, y0: Double, x1: Double, y1: Double)
    }

    static func lineNumbers(_ line: Line, minX: Double) -> [LineNum] {
        var out: [LineNum] = []
        for w in line.words where w.x0 >= minX {
            guard let n = fixNumToken(clean(w.text)), !n.pct else { continue }
            if n.dec == 2 {
                out.append(LineNum(v: n.v, c: w.confidence, x: w.x0,
                                   bbox: (w.x0, w.y0, w.x1, w.y1)))
            } else if n.dec == 0, abs(n.v) >= 1000 {
                // 小数点整颗丢失（dsh candidatesOf）：427476→4274.76 候选进投票，
                // 不再直接丢弃；置信度压低，单路命中时投票会标低置信警告
                out.append(LineNum(v: n.v / 100, c: min(w.confidence, 50), x: w.x0,
                                   bbox: (w.x0, w.y0, w.x1, w.y1)))
            }
        }
        return out
    }

    private static func field(_ v: Double, _ c: Double,
                              bbox: (x0: Double, y0: Double, x1: Double, y1: Double)? = nil) -> ParsedField {
        ParsedField(value: v, confidence: Int(c.rounded()), bbox: bbox)
    }

    // MARK: - 单路解析（对齐 parsePass）
    static func parsePass(words: [OCRWord], kind: OCRKind) -> ParseResult {
        let lines = groupLines(words)
        var res = ParseResult()
        // 锚点：自信认领的代码行 + 没认准的行（候选/未匹配，保留原文）。
        // 没认准绝不猜代码（旧排除法已删）：字段先挂在原文上，确认页点选后并入。
        struct Anchor {
            var code: String?          // nil = 没认准
            var rawName: String
            var candidates: [FundCandidate] = []
            var line: Int
            var y: Double
        }
        var anchors: [Anchor] = []
        for i in lines.indices {
            guard let m = matchFundLine(lines, i) else { continue }
            // 同一行附近已锚定过（折行第二行重复命中）就跳过
            if anchors.contains(where: { abs($0.y - lines[i].yc) < 0.03 }) { continue }
            switch m {
            case .confident(let c):
                if anchors.contains(where: { $0.code == c.code && abs($0.y - lines[i].yc) < 0.10 }) {
                    continue
                }
                anchors.append(Anchor(code: c.code, rawName: leftText(lines[i]),
                                      line: i, y: lines[i].yc))
            case .candidates(let cs), .unmatched(let cs):
                // 分太低的普通文本行不收（标签已过滤，这里再挡一层）
                guard (cs.first?.score ?? 0) >= 0.45 else { continue }
                // 候选里已有自信认领的同代码且就在附近：多半是同一只的折行残影
                anchors.append(Anchor(code: nil, rawName: leftText(lines[i]),
                                      candidates: cs, line: i, y: lines[i].yc))
            }
        }
        anchors.sort { $0.line < $1.line }

        if kind == .holdings {
            for a in anchors {
                let ns = lineNumbers(lines[a.line], minX: 0.40)
                var h = ParsedHolding()
                if let first = ns.first {
                    h.amount = field(abs(first.v), first.c, bbox: first.bbox)
                }
                if ns.count > 1 {
                    h.profit = field(ns[1].v, ns[1].c, bbox: ns[1].bbox)
                } else if let first = ns.first, first.x > 0.72 {
                    h.profit = field(first.v, first.c, bbox: first.bbox)
                    h.amount = nil
                }
                if let code = a.code {
                    res.holdings[code] = h
                } else if h.amount != nil || h.profit != nil {
                    res.unmatched.append(UnmatchedFund(
                        rawName: a.rawName, candidates: a.candidates, holding: h))
                }
            }
            for line in lines {
                if res.pending == nil,
                   let g = regexGroups(line.text, "待确认[^\\d]{0,6}([\\d,]+\\.\\d{2})")?.first,
                   let v = Double(g.replacingOccurrences(of: ",", with: "")) {
                    res.pending = field(v, Double(line.conf))
                }
                if res.pending == nil,
                   let g = regexGroups(line.text, "待确[^\\d]{0,8}?(\\d+)[.\\s](\\d{2})元"),
                   g.count == 2, let v = Double(g[0] + "." + g[1]) {
                    res.pending = field(v, Double(line.conf))
                }
                if res.pending == nil, line.yc < 0.40 {
                    if let g = regexGroups(line.text, "(\\d+)[. ](\\d{2})元"),
                       g.count == 2, let v = Double(g[0] + "." + g[1]) {
                        res.pending = field(v, 50)
                    }
                }
                if res.total == nil,
                   let g = regexGroups(line.text, "总金额[^\\d]{0,6}([\\d,]+\\.\\d{2})")?.first,
                   let v = Double(g.replacingOccurrences(of: ",", with: "")) {
                    res.total = field(v, Double(line.conf))
                }
            }
            // 最大数兜底只许在含页眉的行路跑：普通切片/关键帧顶部最大数
            // 往往是某只基金金额，拿它当总金额会污染投票（本地三段持仓全中招）
            let hasHeader = lines.contains {
                $0.text.contains("待确认") || $0.text.contains("总金额")
                    || $0.text.contains("总资产")
            }
            if res.total == nil, hasHeader {
                var best: ParsedField?
                for line in lines where line.yc <= 0.35 {
                    for n in lineNumbers(line, minX: 0.15) where n.v > 1000 {
                        if best == nil || n.v > best!.value { best = field(n.v, n.c) }
                    }
                }
                res.total = best
            }
        } else {
            for (idx, a) in anchors.enumerated() {
                let end = idx + 1 < anchors.count ? anchors[idx + 1].line : lines.count
                let blockLines = Array(lines[a.line..<end])
                let block = blockLines.map(\.text).joined(separator: "|")
                // 置信度按命中行取，不整卡平均（付款方式/日期/走势图等
                // 垃圾行会稀释，最后一卡最容易跌破阈值误标低置信）
                func lineConf(_ keys: [String]) -> Double {
                    for l in blockLines where keys.contains(where: { l.text.contains($0) }) {
                        return Double(l.conf)
                    }
                    return 60.0
                }
                var p = ParsedPlan()
                if let g = regexGroups(block, "[已己]投(\\d+)期")?.first, let v = Double(g) {
                    p.periods = field(v, lineConf(["期"]))
                }
                if let g = regexGroups(block, "[累票际野肢标][计守]定[投授]([\\d,]+\\.\\d{2})")?.first,
                   let v = Double(g.replacingOccurrences(of: ",", with: "")) {
                    p.cum = field(v, lineConf(["累计", "定投"]))
                }
                let planText = regexGroups(block, "买[入人闪信和]金[额寅]([\\d,]+\\.\\d{2})")?.first
                    ?? regexGroups(block, "每日定投转入([\\d,]+\\.\\d{2})")?.first
                    ?? regexGroups(block, "[每定][期投]金[额寅]([\\d,]+\\.\\d{2})")?.first
                    ?? regexGroups(block, "转入金[额寅]([\\d,]+\\.\\d{2})")?.first
                if let g = planText, let v = Double(g.replacingOccurrences(of: ",", with: "")) {
                    p.plan = field(v, lineConf(["买入金额", "每日定投", "定投金额"]))
                }
                p.cycle = parseCycle(block)
                if block.contains("已暂停") || block.contains("暂停中") {
                    p.state = "paused"
                } else if p.plan != nil {
                    p.state = "active"
                }
                if let code = a.code {
                    res.plans[code] = p
                } else if p.plan != nil || p.periods != nil || p.cum != nil {
                    res.unmatched.append(UnmatchedFund(
                        rawName: a.rawName, candidates: a.candidates, plan: p))
                }
            }
            // 页眉计数锚点：进行中(8) 已暂停(1) → 应有 9 只计划
            for line in lines {
                let active = regexGroups(line.text, "进行中[\\(]?(\\d+)[\\)]")?.first
                let paused = regexGroups(line.text, "已暂停[\\(]?(\\d+)[\\)]")?.first
                if active != nil || paused != nil {
                    res.expectedPlans = (active.flatMap { Int($0) } ?? 0)
                        + (paused.flatMap { Int($0) } ?? 0)
                    break
                }
            }
        }
        return res
    }

    // MARK: - 投票合并（对齐 voteField / mergeResults / validateMerged）
    static func vote(_ cands: [ParsedField?]) -> ParsedField? {
        let cs = cands.compactMap { $0 }
        guard !cs.isEmpty else { return nil }
        struct Group { var v: Double; var votes: Int; var conf: Int }
        var groups: [Int: Group] = [:]
        for c in cs {
            let k = Int((c.value * 100).rounded())
            if var g = groups[k] {
                g.votes += 1; g.conf = max(g.conf, c.confidence); groups[k] = g
            } else {
                groups[k] = Group(v: c.value, votes: 1, conf: c.confidence)
            }
        }
        let sorted = groups.values.sorted {
            $0.votes != $1.votes ? $0.votes > $1.votes : $0.conf > $1.conf
        }
        let top = sorted[0]
        var f = ParsedField(value: top.v, confidence: top.conf,
                            bbox: cs.first(where: {
                                Int(($0.value * 100).rounded()) == Int((top.v * 100).rounded())
                            })?.bbox)
        if sorted.count > 1, sorted[1].votes == top.votes {
            f.flag = "warn"
            f.why = "多路识别不一致（另一结果 \(trimNum(sorted[1].v))），请核对"
        } else if top.votes == 1, cs.count > 1 {
            f.flag = "warn"; f.why = "仅一路识别到，请核对"
        }
        // 多路一致本身就是证据，置信低不标；只有单路命中才标低置信
        if top.conf < 55, top.votes == 1, f.flag.isEmpty {
            f.flag = "warn"; f.why = "识别置信度低，请核对"
        }
        // 保留胜出候选的颜色修正痕迹（符号按颜色修正过要让用户核对）
        if f.flag.isEmpty,
           let marked = cs.first(where: {
               Int(($0.value * 100).rounded()) == Int((top.v * 100).rounded())
                   && !$0.flag.isEmpty
           }) {
            f.flag = marked.flag; f.why = marked.why
        }
        return f
    }

    static func merge(_ results: [ParseResult], kind: OCRKind) -> ParseResult {
        var out = ParseResult()
        var codes = Set<String>()
        for r in results {
            codes.formUnion(r.holdings.keys)
            codes.formUnion(r.plans.keys)
        }
        for code in codes {
            // 全字段皆空的条目是份额类误认的幻影（如华安A截断认成华安C），
            // 留着会进补截名单让用户补一只不存在的基金；真缺整只由
            // 合计/计数锚点兜底发现，不靠幻影条目
            if kind == .holdings {
                let h = ParsedHolding(
                    amount: vote(results.map { $0.holdings[code]?.amount }),
                    profit: vote(results.map { $0.holdings[code]?.profit }))
                if h.amount != nil || h.profit != nil { out.holdings[code] = h }
            } else {
                var pl = ParsedPlan(
                    plan: vote(results.map { $0.plans[code]?.plan }),
                    periods: vote(results.map { $0.plans[code]?.periods }),
                    cum: vote(results.map { $0.plans[code]?.cum }))
                pl.cycle = results.compactMap { $0.plans[code]?.cycle }.first
                pl.state = results.compactMap { $0.plans[code]?.state }.first
                if pl.plan != nil || pl.periods != nil || pl.cum != nil {
                    out.plans[code] = pl
                }
            }
        }
        // 未匹配行跨路合并：同原文投票字段；若某一路已自信认出候选第一名
        // 且该代码已进结果，这条原文多半是同一只的残影，丢弃防重复点选
        var unmatchedByRaw: [String: [UnmatchedFund]] = [:]
        for r in results {
            for u in r.unmatched { unmatchedByRaw[u.rawName, default: []].append(u) }
        }
        for (raw, group) in unmatchedByRaw {
            // 只丢「原文与已认领基金名完全一致」的残影；A/C 候选第一名
            // 已认领不代表这行就是它（可能是另一份额类），不能丢
            if let first = group.first?.candidates.first,
               FundMatcher.normalize(raw) == FundMatcher.normalize(first.name),
               out.holdings[first.code] != nil || out.plans[first.code] != nil {
                continue
            }
            var merged = UnmatchedFund(rawName: raw,
                                       candidates: group.first?.candidates ?? [])
            if kind == .holdings {
                merged.holding = ParsedHolding(
                    amount: vote(group.map { $0.holding?.amount }),
                    profit: vote(group.map { $0.holding?.profit }))
                if merged.holding?.amount == nil && merged.holding?.profit == nil {
                    continue
                }
            } else {
                var pl = ParsedPlan(
                    plan: vote(group.map { $0.plan?.plan }),
                    periods: vote(group.map { $0.plan?.periods }),
                    cum: vote(group.map { $0.plan?.cum }))
                pl.cycle = group.compactMap { $0.plan?.cycle }.first
                pl.state = group.compactMap { $0.plan?.state }.first
                merged.plan = pl
                if pl.plan == nil && pl.periods == nil && pl.cum == nil { continue }
            }
            out.unmatched.append(merged)
        }
        out.unmatched.sort { $0.rawName < $1.rawName }
        out.pending = vote(results.map(\.pending))
        out.total = vote(results.map(\.total))
        // 计数锚点取众数：单路把已暂停(1)读成(0)不污染
        let counts = results.compactMap(\.expectedPlans)
        if !counts.isEmpty {
            var freq: [Int: Int] = [:]
            for c in counts { freq[c, default: 0] += 1 }
            out.expectedPlans = freq.max { $0.value < $1.value }?.key
        }
        validate(&out, kind: kind)
        return out
    }

    static func validate(_ out: inout ParseResult, kind: OCRKind) {
        if kind == .holdings {
            let sum = out.holdings.values.reduce(0.0) { $0 + ($1.amount?.value ?? 0) }
            if let total = out.total, sum > total.value * 1.01 {
                // 合计超总金额：多半 total 本身误认（基金金额冒充），
                // 只标 total 判坏触发补认，不连坐所有金额
                out.total?.flag = "bad"
                out.total?.why =
                    "持仓合计 \(trimNum(sum)) 超过总资产 \(trimNum(total.value))，总金额疑似误认"
            }
            for code in out.holdings.keys {
                if let amt = out.holdings[code]?.amount, amt.value <= 0 {
                    out.holdings[code]?.amount?.flag = "bad"
                    out.holdings[code]?.amount?.why = "金额不合理"
                }
                if let pro = out.holdings[code]?.profit,
                   let amt = out.holdings[code]?.amount,
                   amt.value > 0, abs(pro.value) > amt.value, pro.flag.isEmpty {
                    out.holdings[code]?.profit?.flag = "warn"
                    out.holdings[code]?.profit?.why = "收益绝对值大于金额，请核对符号/数字"
                }
            }
        } else {
            // 期数×每日≠累计是常态（限额截断/改额/失败），不报警告；
            // 买入金额没识别到但累计/期数为整数元时静默推断计划/日
            for code in out.plans.keys {
                var p = out.plans[code]!
                if p.plan == nil, let per = p.periods, per.value > 0,
                   let cum = p.cum, cum.value > 0 {
                    let cents = Int((cum.value * 100).rounded())
                    let periods = Int(per.value)
                    if periods > 0, cents % periods == 0, (cents / periods) % 100 == 0 {
                        let q = Double(cents / periods) / 100
                        if q >= 1, q <= 100000 {
                            // 累计÷期数只是推断（改过金额就错）：标注待确认，
                            // 不再静默当真值
                            p.plan = ParsedField(
                                value: q,
                                confidence: min(per.confidence, cum.confidence),
                                flag: "warn",
                                why: "买入金额没看清，按累计÷期数推断，请核对",
                                inferred: true)
                        }
                    }
                }
                if let plan = p.plan, !plan.inferred, plan.value <= 0 || plan.value > 100000 {
                    p.plan?.flag = "bad"; p.plan?.why = "计划金额不合理"
                }
                out.plans[code] = p
            }
        }
    }

    private static func trimNum(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v)
    }

    // MARK: - 正则小工具
    static func regexMatch(_ s: String, _ pattern: String) -> NSTextCheckingResult? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    static func regexGroups(_ s: String, _ pattern: String) -> [String]? {
        guard let m = regexMatch(s, pattern) else { return nil }
        var out: [String] = []
        for i in 1..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: s) { out.append(String(s[r])) }
        }
        return out
    }

    static func regexReplace(_ s: String, _ pattern: String, _ template: String,
                             caseInsensitive: Bool = false) -> String {
        let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return s }
        return re.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }
}
