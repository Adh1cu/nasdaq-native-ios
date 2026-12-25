import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

enum ImportMode { case full, calibrate }

/// 导入数据向导（用户 2026-12-24 定流程）：
/// 入口叫「导入数据」，进来先选视频还是截图。
/// 视频：传两个——持仓视频、计划视频，都识别完再统一看结果补录。
/// 截图：持仓截图、计划截图两步。补录统一在结果页按类提示去哪截图，
/// 不在每张卡片里混着要持仓又要计划。识别 Vision OCR + 字段投票，
/// 不让用户填数字。校准为单步，只更新已有持仓。
struct ImportView: View {
    var mode: ImportMode
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    enum Method { case video, screenshot }
    enum Step: Equatable {
        case choose, holdings, plans, confirm, calibrate, calConfirm, newPlan
    }
    @State private var step: Step = .choose
    @State private var method: Method = .video
    @State private var holdingsResult = ParseResult()
    @State private var plansResult = ParseResult()
    @State private var busyText: String?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var supplementKind: OCRKind?
    @State private var calJoin: [String: Bool] = [:]
    @State private var joinedNew: [String] = []
    @State private var showPicker = false
    @State private var pickerKind: OCRKind = .holdings
    @State private var pickerVideo = true   // 当前选择器只收视频还是只收截图
    @State private var supplementNote: String?   // 补录后提示（已补充完成/还差几只）
    @State private var cycleChoice: [String: String] = [:]  // code -> 周期选项键（认不出时用户选）

    var body: some View {
        PageScroll {
            switch step {
            case .choose: chooseStep
            case .holdings: holdingsStep
            case .plans: plansStep
            case .confirm: confirmStep
            case .calibrate: calibrateStep
            case .calConfirm: calConfirmStep
            case .newPlan: newPlanStep
            }
            if let busyText {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(busyText).foregroundStyle(theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle(mode == .calibrate ? "校准持仓" : "导入数据")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
        }
        .onAppear {
            if mode == .calibrate { step = .calibrate }
            startGuide()
        }
        .onDisappear { ImportGuide.shared.end() }
        .onChange(of: step) { _, _ in updateGuide() }
        .onChange(of: busyText) { _, _ in updateGuide() }
        .photosPicker(isPresented: $showPicker, selection: $pickerItems,
                      maxSelectionCount: pickerVideo ? 1 : 12,
                      matching: pickerVideo ? .videos : .images)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            let kind = pickerKind
            pickerItems = []
            Task { await handlePicked(items, kind: kind) }
        }
    }

    // MARK: - 选方法
    private var chooseStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("怎么导入？").font(theme.displayFont(size: 28))
            Text("两种都行，识别都在本机完成，不用填数字。")
                .foregroundStyle(theme.muted)
            methodCard(
                icon: "video.fill", title: "视频导入",
                desc: "录两个视频：一个滑持仓，一个滑计划。传上来自动识别。",
                method: .video)
            methodCard(
                icon: "photo.on.rectangle", title: "截图导入",
                desc: "截持仓列表和计划列表，可多选一起传。",
                method: .screenshot)
            ParticleSphere().frame(height: 200)
        }
    }

    private func methodCard(icon: String, title: String, desc: String,
                            method m: Method) -> some View {
        Button {
            method = m
            step = .holdings
        } label: {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 26))
                    .foregroundStyle(theme.accent)
                    .frame(width: 52, height: 52)
                    .background(theme.accentBg, in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(theme.text)
                    Text(desc).font(.subheadline).foregroundStyle(theme.muted)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.muted)
            }
            .padding(18)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24)
                .strokeBorder(theme.glassBorder, lineWidth: 1))
        }
        .disabled(busyText != nil)
    }

    // MARK: - 步骤页
    private var holdingsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepDots(1)
            Text(method == .video ? "持仓视频" : "截持仓")
                .font(theme.displayFont(size: 28))
            Text(method == .video
                 ? "在支付宝「基金 → 持有」录屏，从上滑到底，全部持仓都滑到。录完传这个视频。"
                 : "支付宝「基金 → 持有」，截全全部持仓，别截断，可多选。")
                .foregroundStyle(theme.muted)
            uploadButton(method == .video ? "选择持仓视频" : "选择持仓截图",
                         kind: .holdings, video: method == .video)
            Button("换一种导入方法") { step = .choose }
                .foregroundStyle(theme.accent)
            ParticleSphere().frame(height: 200)
        }
    }

    private var plansStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepDots(2)
            Text(method == .video ? "计划视频" : "截计划")
                .font(theme.displayFont(size: 28))
            Text(method == .video
                 ? "再录一个：支付宝「持有 → 买卖计划」从上滑到底，每条计划的买入金额都滑到。"
                 : "支付宝「持有 → 买卖计划」，截全每条计划，买入金额别截断。")
                .foregroundStyle(theme.muted)
            HStack(alignment: .top, spacing: 12) {
                Text("!").font(.headline).foregroundStyle(theme.amberText)
                    .frame(width: 26, height: 26)
                    .background(theme.amberBg, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(method == .video ? "已暂停的计划也要滑到" : "已暂停的计划也要截")
                        .font(.headline)
                    Text("别只\(method == .video ? "滑" : "截")正在扣款的。漏了暂停计划，投入金额会算错。")
                        .font(.subheadline).foregroundStyle(theme.muted)
                }
            }
            .padding(16)
            .background(theme.amberBg, in: RoundedRectangle(cornerRadius: 20))
            uploadButton(method == .video ? "选择计划视频" : "选择计划截图",
                         kind: .plans, video: method == .video)
            Button("没有计划，跳过") { step = .confirm }
                .foregroundStyle(theme.accent)
            ParticleSphere().frame(height: 200)
        }
    }

    private var calibrateStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("校准持仓").font(theme.displayFont(size: 28))
            Text("支付宝「基金 → 持有」，录一段滑到底的视频，或截全全部持仓。只更新金额和份额，计划不动。")
                .foregroundStyle(theme.muted)
            uploadButton("选择持仓视频", kind: .holdings, video: true)
            uploadButton("选择持仓截图", kind: .holdings, video: false)
            ParticleSphere().frame(height: 180)
            GlassCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前估算").font(.caption).foregroundStyle(theme.muted)
                    Text(store.user.holdings.isEmpty ? "—" : Fmt.money(store.totalAmount))
                        .font(theme.displayFont(size: 30)).monospacedDigit()
                    Text(store.user.lastCalibratedAt == nil
                         ? "还没校准过。截一次，份额就对齐了。"
                         : "上次校准 \(String((store.user.lastCalibratedAt ?? "").prefix(10)))")
                        .font(.subheadline).foregroundStyle(theme.muted)
                }
            }
        }
    }

    private var newPlanStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新基金已加入").font(theme.displayFont(size: 28))
            Text("\(joinedNew.map { store.fund($0).name }.joined(separator: "、")) 已加入持仓。再补计划：支付宝「持有 → 买卖计划」，买入金额别截断。")
                .foregroundStyle(theme.muted)
            uploadButton("选择计划视频", kind: .plans, video: true)
            uploadButton("选择计划截图", kind: .plans, video: false)
            Button("暂无计划，先跳过") { dismiss() }
                .foregroundStyle(theme.accent)
        }
    }

    private func stepDots(_ current: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { i in
                Capsule()
                    .fill(i <= current ? theme.accent : theme.fill)
                    .frame(height: 4)
            }
        }
    }

    private func uploadButton(_ title: String, kind: OCRKind, video: Bool) -> some View {
        Button {
            pickerKind = kind
            pickerVideo = video
            showPicker = true
        } label: {
            VStack(spacing: 8) {
                Image(systemName: video ? "video.badge.plus" : "photo.on.rectangle")
                    .font(.system(size: 30))
                Text(title).font(.headline)
                Text(video ? "抽帧识别，正常速度滑就行" : "可多选").font(.caption)
            }
            .foregroundStyle(theme.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28)
                .strokeBorder(theme.accentBorder, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        }
        .disabled(busyText != nil)
    }

    // MARK: - 确认页（全量导入）：两个视频/两组截图都看完，补录按类统一提示
    private var confirmCodes: [String] {
        Array(Set(holdingsResult.holdings.keys).union(plansResult.plans.keys))
            .sorted {
                let a = holdingsResult.holdings[$0]?.amount?.value ?? -1
                let b = holdingsResult.holdings[$1]?.amount?.value ?? -1
                return a != b ? a > b : $0 < $1
            }
    }

    // 没看清 = 字段缺失或判坏（bad）；warn（单路命中/置信低/多路不一致）值还在，
    // 只在卡片上标请核对，不进补截名单——否则完整视频也会报一堆没看清，
    // 补截回来还是单路 warn，提示永远清不掉（2026-12-25 真机实测）
    /// 持仓/计划各自完整性：仅持仓（无定投）、仅计划（份额未确认）合法，
    /// 不因对方没这只就报没看清
    private func holdIssue(_ code: String) -> Bool {
        guard let h = holdingsResult.holdings[code] else { return false }
        return h.amount == nil || h.amount?.flag == "bad"
            || h.profit == nil || h.profit?.flag == "bad"
    }
    private func planIssue(_ code: String) -> Bool {
        guard let p = plansResult.plans[code] else { return false }
        return p.plan == nil || p.plan?.flag == "bad"
    }

    private var confirmStep: some View {
        let codes = confirmCodes
        let sum = codes.reduce(0.0) { $0 + (holdingsResult.holdings[$1]?.amount?.value ?? 0) }
            + holdingsResult.unmatched.reduce(0.0) { $0 + ($1.holding?.amount?.value ?? 0) }
        let totalOff = holdingsResult.total.map {
            sum > 0 && (sum < $0.value * 0.99 || sum > $0.value * 1.01)
        } ?? false
        let holdMissing = codes.filter { holdIssue($0) }
        let planMissing = codes.filter { planIssue($0) }
        return VStack(alignment: .leading, spacing: 14) {
            stepDots(3)
            Text("看结果").font(theme.displayFont(size: 28))
            Text(codes.isEmpty ? "没识别到，重新导入。"
                 : "识别到 \(codes.count) 只。没看清的在下面统一补。")
                .foregroundStyle(theme.muted)
            if let supplementNote {
                Label(supplementNote, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(theme.greenBg, in: RoundedRectangle(cornerRadius: 16))
            }
            if totalOff || !holdMissing.isEmpty {
                supplementCard(
                    title: "持仓没看清",
                    names: holdMissing.map { store.fund($0).name },
                    guide: totalOff && holdMissing.isEmpty
                        ? "持仓没截全。去支付宝「基金 → 持有」截图，截全全部持仓，别截断。"
                        : "去支付宝「基金 → 持有」截图，滑到上面这几只，金额和收益别截断。",
                    kind: .holdings)
            }
            if !planMissing.isEmpty {
                supplementCard(
                    title: "计划没看清",
                    names: planMissing.map { store.fund($0).name },
                    guide: "去支付宝「持有 → 买卖计划」截图，滑到上面这几只，买入金额别截断。已暂停的计划也要截。",
                    kind: .plans)
            }
            ForEach(codes, id: \.self) { code in
                confirmCard(code)
            }
            unmatchedSection(kind: .holdings)
            unmatchedSection(kind: .plans)
            if let pending = holdingsResult.pending {
                Text("买入待确认 \(Fmt.money(pending.value))，保存时一并记下时间。")
                    .font(.subheadline).foregroundStyle(theme.muted)
            }
            Text("未在本次导入中的已有持仓会保留，手动记录不丢。")
                .font(.subheadline).foregroundStyle(theme.muted)
            HStack(spacing: 12) {
                Button("重新导入") {
                    holdingsResult = ParseResult(); plansResult = ParseResult()
                    supplementNote = nil
                    step = .choose
                }
                .buttonStyle(.bordered)
                Button("保存") { saveFullImport(codes) }
                    .buttonStyle(AccentButtonStyle(theme: theme))
                    .disabled(codes.isEmpty)
            }
        }
    }

    /// 补录统一入口：一类一个，写清去哪截图，补完合并回结果页
    private func supplementCard(title: String, names: [String],
                                guide: String, kind: OCRKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(theme.amberText)
            if !names.isEmpty {
                Text(names.joined(separator: "、")).font(.subheadline)
            }
            Text(guide).font(.subheadline).foregroundStyle(theme.muted)
            Button(kind == .holdings ? "补截持仓" : "补截计划") {
                supplementKind = kind
                pickerKind = kind
                pickerVideo = false
                showPicker = true
            }
            .buttonStyle(AccentButtonStyle(theme: theme))
            .disabled(busyText != nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(theme.amberBg, in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder
    private func confirmCard(_ code: String) -> some View {
        let h = holdingsResult.holdings[code]
        let p = plansResult.plans[code]
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(FundMatcher.shared.name(of: code) ?? store.fund(code).name)
                    .font(.headline)
                if h == nil {
                    Text("仅计划，份额还没确认").font(.caption)
                        .foregroundStyle(theme.muted)
                } else if p == nil {
                    Text("仅持仓，没有定投计划").font(.caption)
                        .foregroundStyle(theme.muted)
                }
                if p?.state == "paused" {
                    Text("计划已暂停").font(.caption).foregroundStyle(theme.amberText)
                }
                HStack(spacing: 18) {
                    fieldCell("金额", h?.amount.map { Fmt.money($0.value) })
                    fieldCell("收益", h?.profit.map { Fmt.smoney($0.value) },
                              color: h?.profit.map {
                                  Palette(theme: theme, intl: store.user.upDownIntl)
                                      .trend($0.value)
                              })
                    fieldCell("计划", p?.plan.map { "¥\(Fmt.daily($0.value).dropFirst())" })
                }
                if let p, p.plan != nil {
                    if let cycle = p.cycle, cycle.frequency != .unknown {
                        Text("周期：\(cycleText(cycle))").font(.caption)
                            .foregroundStyle(theme.muted)
                    } else {
                        HStack(spacing: 8) {
                            Text("周期没看清，选一下").font(.caption)
                                .foregroundStyle(theme.amberText)
                            Picker("周期", selection: Binding(
                                get: { cycleChoice[code] ?? "unknown" },
                                set: { cycleChoice[code] = $0 })) {
                                Text("不确定").tag("unknown")
                                Text("每日").tag("daily")
                                Text("每周一").tag("weekly2")
                                Text("每周三").tag("weekly4")
                                Text("每周五").tag("weekly6")
                                Text("每月1号").tag("monthly1")
                                Text("每月15号").tag("monthly15")
                            }
                            .pickerStyle(.menu)
                        }
                    }
                }
                if let why = [h?.amount?.why, h?.profit?.why, p?.plan?.why]
                    .compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    Text(why).font(.caption).foregroundStyle(theme.amberText)
                }
            }
        }
    }

    private func fieldCell(_ label: String, _ value: String?, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(theme.muted)
            Text(value ?? "没看清")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(value == nil ? theme.amberText : (color ?? theme.text))
        }
    }


    private func cycleText(_ cycle: PlanCycle) -> String {
        switch cycle.frequency {
        case .daily: return cycle.interval > 1 ? "每\(cycle.interval)天" : "每日"
        case .weekly:
            let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let wd = cycle.weekday.flatMap { names.indices.contains($0) ? names[$0] : nil } ?? ""
            return (cycle.interval > 1 ? "每\(cycle.interval)周" : "每周") + wd
        case .monthly:
            let base = cycle.interval > 1 ? "每\(cycle.interval)个月" : "每月"
            return base + (cycle.dayOfMonth.map { "\($0)号" } ?? "")
        case .unknown: return "不确定"
        }
    }

    private func chosenCycle(_ code: String, parsed: PlanCycle?) -> PlanCycle {
        if let parsed, parsed.frequency != .unknown { return parsed }
        switch cycleChoice[code] {
        case "daily": return .daily
        case "weekly2": return PlanCycle(frequency: .weekly, interval: 1, weekday: 2)
        case "weekly4": return PlanCycle(frequency: .weekly, interval: 1, weekday: 4)
        case "weekly6": return PlanCycle(frequency: .weekly, interval: 1, weekday: 6)
        case "monthly1": return PlanCycle(frequency: .monthly, interval: 1, dayOfMonth: 1)
        case "monthly15": return PlanCycle(frequency: .monthly, interval: 1, dayOfMonth: 15)
        default: return .unknown
        }
    }

    /// 没认准的行：原文 + 候选点选，不猜代码；不想要的可忽略
    @ViewBuilder
    private func unmatchedSection(kind: OCRKind) -> some View {
        let items = kind == .holdings ? holdingsResult.unmatched : plansResult.unmatched
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(kind == .holdings ? "这几只没认准，点一下是哪只" : "这几条计划没认准，点一下是哪只")
                    .font(.headline).foregroundStyle(theme.amberText)
                ForEach(items) { item in
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.rawName).font(.subheadline.weight(.semibold))
                            if let amount = item.holding?.amount {
                                Text("金额 \(Fmt.money(amount.value))")
                                    .font(.caption).foregroundStyle(theme.muted)
                            }
                            if let plan = item.plan?.plan {
                                Text("每期 \(Fmt.money(plan.value))")
                                    .font(.caption).foregroundStyle(theme.muted)
                            }
                            ForEach(item.candidates) { cand in
                                Button(cand.name) { pickUnmatched(item, code: cand.code, kind: kind) }
                                    .buttonStyle(.bordered)
                            }
                            Button("不是基金，忽略") { dropUnmatched(item, kind: kind) }
                                .font(.caption).foregroundStyle(theme.muted)
                        }
                    }
                }
            }
        }
    }

    private func pickUnmatched(_ item: UnmatchedFund, code: String, kind: OCRKind) {
        if kind == .holdings {
            if let h = item.holding { holdingsResult.holdings[code] = h }
            holdingsResult.unmatched.removeAll { $0.rawName == item.rawName }
        } else {
            if let p = item.plan { plansResult.plans[code] = p }
            plansResult.unmatched.removeAll { $0.rawName == item.rawName }
        }
    }

    private func dropUnmatched(_ item: UnmatchedFund, kind: OCRKind) {
        if kind == .holdings {
            holdingsResult.unmatched.removeAll { $0.rawName == item.rawName }
        } else {
            plansResult.unmatched.removeAll { $0.rawName == item.rawName }
        }
    }

    // MARK: - 校准确认
    private var calExisting: [String] {
        let existing = Set(store.user.holdings.map(\.code))
        return holdingsResult.holdings.keys
            .filter { existing.contains($0) && holdingsResult.holdings[$0]?.amount != nil }
            .sorted()
    }
    private var calNew: [String] {
        let existing = Set(store.user.holdings.map(\.code))
        return holdingsResult.holdings.keys
            .filter { !existing.contains($0) && holdingsResult.holdings[$0]?.amount != nil }
            .sorted()
    }

    private var calConfirmStep: some View {
        let existing = calExisting
        let new = calNew
        let missed = store.user.holdings.filter { !existing.contains($0.code) }
        let undecided = new.filter { calJoin[$0] == nil }
        let canSave = (!existing.isEmpty || new.contains { calJoin[$0] == true })
            && undecided.isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            Text(existing.isEmpty ? "校准" : "校准这 \(existing.count) 只")
                .font(theme.displayFont(size: 28))
            if !existing.isEmpty {
                Text("保存后份额按最新净值重新对齐，计划不动。")
                    .foregroundStyle(theme.muted)
            }
            if !new.isEmpty {
                Text("另外识别到 \(new.count) 只新基金，选一下加不加入。")
                    .foregroundStyle(theme.muted)
            }
            if existing.isEmpty && new.isEmpty {
                Text("没识别到持仓，换一段清晰的视频或截图再试。")
                    .foregroundStyle(theme.muted)
            }
            if !missed.isEmpty {
                Text("没截到的 \(missed.count) 只保持原样：\(missed.map { store.fund($0.code).name }.joined(separator: "、"))。")
                    .foregroundStyle(theme.muted)
            }
            unmatchedSection(kind: .holdings)
            ForEach(existing, id: \.self) { code in calCard(code, isNew: false) }
            ForEach(new, id: \.self) { code in calCard(code, isNew: true) }
            HStack(spacing: 12) {
                Button("重截") {
                    holdingsResult = ParseResult(); calJoin = [:]; step = .calibrate
                }
                .buttonStyle(.bordered)
                Button("校准份额") { saveCalibrate() }
                    .buttonStyle(AccentButtonStyle(theme: theme))
                    .disabled(!canSave)
            }
        }
    }

    @ViewBuilder
    private func calCard(_ code: String, isNew: Bool) -> some View {
        let h = holdingsResult.holdings[code]
        let p = plansResult.plans[code]
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(FundMatcher.shared.name(of: code) ?? store.fund(code).name)
                    .font(.headline)
                if h == nil {
                    Text("仅计划，份额还没确认").font(.caption)
                        .foregroundStyle(theme.muted)
                } else if p == nil {
                    Text("仅持仓，没有定投计划").font(.caption)
                        .foregroundStyle(theme.muted)
                }
                if p?.state == "paused" {
                    Text("计划已暂停").font(.caption).foregroundStyle(theme.amberText)
                }
                HStack(spacing: 18) {
                    fieldCell("金额", h?.amount.map { Fmt.money($0.value) })
                    fieldCell("收益", h?.profit.map { Fmt.smoney($0.value) },
                              color: h?.profit.map {
                                  Palette(theme: theme, intl: store.user.upDownIntl)
                                      .trend($0.value)
                              })
                }
                if isNew {
                    Text("新加仓的，加入持仓吗？").font(.subheadline)
                    HStack(spacing: 10) {
                        Button("加入") { calJoin[code] = true }
                            .buttonStyle(.borderedProminent)
                            .tint(calJoin[code] == true ? theme.accent : theme.fill)
                        Button("不加入") { calJoin[code] = false }
                            .buttonStyle(.bordered)
                            .tint(calJoin[code] == false ? theme.accent : theme.muted)
                    }
                }
            }
        }
    }

    // MARK: - 媒体处理
    private struct MovieFile: Transferable {
        var url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(contentType: .movie) { movie in
                SentTransferredFile(movie.url)
            } importing: { received in
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + ".mov")
                try FileManager.default.copyItem(at: received.file, to: copy)
                return MovieFile(url: copy)
            }
        }
    }

    private func handlePicked(_ items: [PhotosPickerItem], kind: OCRKind) async {
        busyText = "识别中…"
        defer { busyText = nil }
        await store.ensureCatalog()   // 目录索引就绪再识别，匹配才有全量字典
        var images: [CGImage] = []
        var outcome: MediaOCR.Outcome?
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }),
               let movie = try? await item.loadTransferable(type: MovieFile.self) {
                let videoOutcome = await MediaOCR.recognizeVideo(
                    url: movie.url, kind: kind) { text in
                        Task { @MainActor in busyText = text }
                    }
                outcome = mergeOutcomes(outcome, videoOutcome)
            } else if let data = try? await item.loadTransferable(type: Data.self),
                      let image = MediaOCR.cgImage(from: data) {
                images.append(image)
            }
        }
        if !images.isEmpty {
            let imageOutcome = await MediaOCR.recognizeImages(
                images, kind: kind) { text in
                    Task { @MainActor in busyText = text }
                }
            outcome = mergeOutcomes(outcome, imageOutcome)
        }
        guard let outcome else { return }
        applyOutcome(outcome, kind: kind)
    }

    private func mergeOutcomes(_ a: MediaOCR.Outcome?,
                               _ b: MediaOCR.Outcome) -> MediaOCR.Outcome {
        guard let a else { return b }
        return MediaOCR.Outcome(
            holdings: OCRParser.merge([a.holdings, b.holdings], kind: .holdings),
            plans: OCRParser.merge([a.plans, b.plans], kind: .plans),
            framesUsed: a.framesUsed + b.framesUsed)
    }

    private func applyOutcome(_ outcome: MediaOCR.Outcome, kind: OCRKind) {
        if let supKind = supplementKind {
            supplementKind = nil
            // 补录走投票合并：与原结果一致的字段票数变 2，单路 warn 自动清除；
            // 原来缺失、补录才有的字段单候选不标 warn。补齐后提示自动消失。
            let codesBefore = confirmCodes
            let missingBefore = codesBefore.filter {
                supKind == .holdings ? holdIssue($0) : planIssue($0)
            }
            if supKind == .holdings {
                holdingsResult = OCRParser.merge([holdingsResult, outcome.holdings],
                                                 kind: .holdings)
            } else {
                plansResult = OCRParser.merge([plansResult, outcome.plans],
                                              kind: .plans)
            }
            let missingAfter = confirmCodes.filter {
                supKind == .holdings ? holdIssue($0) : planIssue($0)
            }
            let kindName = supKind == .holdings ? "持仓" : "计划"
            if missingAfter.isEmpty && !missingBefore.isEmpty {
                supplementNote = "\(kindName)已补充完成，\(confirmCodes.count) 只都齐了。"
            } else if missingAfter.count < missingBefore.count {
                supplementNote = "\(kindName)已补充 \(missingBefore.count - missingAfter.count) 只，"
                    + "还差 \(missingAfter.map { store.fund($0).name }.joined(separator: "、"))。"
            } else {
                supplementNote = nil
            }
            step = .confirm
            return
        }
        switch step {
        case .holdings:
            // 持仓看完不跳步：计划视频/截图还要单独传，两个都看完才统一补录
            holdingsResult = outcome.holdings
            step = .plans
        case .plans:
            plansResult = outcome.plans
            step = .confirm
        case .calibrate:
            holdingsResult = outcome.holdings
            calJoin = [:]
            step = .calConfirm
        case .newPlan:
            for code in joinedNew {
                guard let idx = store.user.holdings.firstIndex(where: { $0.code == code }),
                      let got = outcome.plans.plans[code] else { continue }
                if let plan = got.plan {
                    store.user.holdings[idx].plan = plan.value
                    store.user.holdings[idx].planState =
                        got.state ?? (plan.value > 0 ? "active" : "unknown")
                    store.user.holdings[idx].planCycle =
                        got.cycle ?? store.user.holdings[idx].planCycle ?? .unknown
                }
                if let periods = got.periods {
                    store.user.holdings[idx].periods = Int(periods.value)
                }
                if let cum = got.cum { store.user.holdings[idx].cum = cum.value }
            }
            store.saveUser()
            dismiss()
        default:
            break
        }
    }

    // MARK: - 灵动岛引导
    private var guideContent: (title: String, instruction: String, progress: Double) {
        if busyText != nil {
            return ("识别中", "别关 App，正在读录屏里的持仓和计划", 0.75)
        }
        switch step {
        case .choose:
            return ("导入数据", "选视频或截图，视频要录持仓和计划两个", 0.1)
        case .holdings:
            return ("录屏滑持仓", "支付宝「基金 → 持有」从上滑到底，全部持仓都滑到", 0.3)
        case .plans:
            return ("录屏滑计划", "支付宝「持有 → 买卖计划」滑到底，已暂停的计划也要滑到", 0.55)
        case .confirm:
            return ("核对结果", "回纳指管家看识别结果，缺的按提示补截", 0.9)
        case .calibrate:
            return ("录屏滑持仓", "支付宝「基金 → 持有」从上滑到底，别截断", 0.4)
        case .calConfirm:
            return ("核对校准", "回纳指管家确认份额校准结果", 0.9)
        case .newPlan:
            return ("补截计划", "新基金的计划页滑一遍，或跳过", 0.95)
        }
    }
    private func startGuide() {
        guard store.user.importGuideEnabled else { return }
        let g = guideContent
        ImportGuide.shared.start(modeName: mode == .calibrate ? "校准持仓" : "导入数据",
                                 title: g.title, instruction: g.instruction,
                                 progress: g.progress)
    }
    private func updateGuide() {
        guard store.user.importGuideEnabled else { return }
        let g = guideContent
        ImportGuide.shared.update(title: g.title, instruction: g.instruction,
                                  progress: g.progress)
    }

    // MARK: - 保存
    /// 按 code 合并保存：本次导入的更新金额/计划，未导入的已有持仓保留，
    /// 手动字段（备注/流水/首次导入日/手动周期）不丢。pending 带时间戳保存。
    private func saveFullImport(_ codes: [String]) {
        var byCode: [String: Holding] = [:]
        for h in store.user.holdings { byCode[h.code] = h }
        for code in codes {
            var h = byCode[code] ?? Holding(code: code)
            let gotH = holdingsResult.holdings[code]
            let gotP = plansResult.plans[code]
            if let gotH {
                if let amount = gotH.amount { h.amount = amount.value }
                if let profit = gotH.profit { h.profit = profit.value }
                h.cost = h.amount - h.profit
                if let nav = store.fund(code).nav, nav > 0, h.amount > 0 {
                    h.shares = h.amount / nav
                }
            }
            if h.firstSeenAt == nil {
                h.firstSeenAt = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
            }
            h.nameSnapshot = FundMatcher.shared.name(of: code) ?? h.nameSnapshot
            if let gotP {
                if let plan = gotP.plan { h.plan = plan.value }
                if let periods = gotP.periods { h.periods = Int(periods.value) }
                if let cum = gotP.cum { h.cum = cum.value }
                h.planCycle = chosenCycle(code, parsed: gotP.cycle)
                h.planState = gotP.state ?? (h.plan > 0 ? "active" : h.planState)
            } else if gotH != nil, byCode[code] == nil {
                // 新导入的仅持仓：无计划是合法状态，不标 unknown 催补截
                h.planState = "none"
                h.planCycle = nil
            }
            byCode[code] = h
        }
        store.user.holdings = byCode.values.sorted { $0.amount > $1.amount }
        if let pending = holdingsResult.pending {
            store.user.pending = pending.value
            store.user.pendingUpdatedAt = ISO8601DateFormatter().string(from: Date())
        }
        store.user.lastCalibratedAt = ISO8601DateFormatter().string(from: Date())
        store.saveUser()
        store.recordSnapshot()
        store.refreshCustomWords()
        dismiss()
    }

    private func saveCalibrate() {
        for idx in store.user.holdings.indices {
            let code = store.user.holdings[idx].code
            guard let got = holdingsResult.holdings[code], let amount = got.amount else { continue }
            store.user.holdings[idx].amount = amount.value
            if let profit = got.profit { store.user.holdings[idx].profit = profit.value }
            store.user.holdings[idx].cost =
                store.user.holdings[idx].amount - store.user.holdings[idx].profit
            if let nav = store.fund(code).nav, nav > 0, amount.value > 0 {
                store.user.holdings[idx].shares = amount.value / nav
            }
        }
        joinedNew = calNew.filter { calJoin[$0] == true }
        for code in joinedNew {
            guard let got = holdingsResult.holdings[code], let amount = got.amount else { continue }
            var h = Holding(code: code)
            h.firstSeenAt = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
            h.amount = amount.value
            h.profit = got.profit?.value ?? 0
            h.cost = h.amount - h.profit
            if let nav = store.fund(code).nav, nav > 0, h.amount > 0 {
                h.shares = h.amount / nav
            }
            store.user.holdings.append(h)
        }
        store.user.lastCalibratedAt = ISO8601DateFormatter().string(from: Date())
        store.saveUser()
        store.recordSnapshot()
        if joinedNew.isEmpty {
            dismiss()
        } else {
            step = .newPlan
        }
    }
}

/// 3D 粒子球：周期性散开再聚拢，颜色随主题（对齐网页版导入页装饰）
struct ParticleSphere: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Particle {
        var x: Double; var y: Double; var z: Double
        var amp: Double; var phase: Double; var size: Double
    }

    private static let particles: [Particle] = {
        let n = 430
        let golden = Double.pi * (3 - sqrt(5.0))
        return (0..<n).map { i in
            let y = 1 - (Double(i) / Double(n - 1)) * 2
            let r = sqrt(max(0, 1 - y * y))
            let theta = golden * Double(i)
            return Particle(x: cos(theta) * r, y: y, z: sin(theta) * r,
                            amp: 0.35 + Double((i * 37) % 85) / 100,
                            phase: Double((i * 53) % 628) / 100,
                            size: 0.7 + Double((i * 29) % 90) / 100)
        }
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let pulse = reduceMotion ? 0
                    : pow((sin(t / 9 * Double.pi * 2 - Double.pi / 2) + 1) / 2, 1.6)
                let rotY = reduceMotion ? 0.6 : t * 0.12
                let tilt = 0.38
                let cx = size.width / 2, cy = size.height / 2
                let radius = min(size.width, size.height) * 0.31
                var projected: [(x: Double, y: Double, z: Double, persp: Double, size: Double)] = []
                for p in Self.particles {
                    let spread = 1 + pulse * p.amp * 0.5
                    var x = p.x * spread, y = p.y * spread, z = p.z * spread
                    if pulse > 0 {
                        x += sin(t * 1.1 + p.phase) * pulse * 0.05
                        z += cos(t * 0.9 + p.phase) * pulse * 0.05
                    }
                    let x1 = x * cos(rotY) + z * sin(rotY)
                    let z1 = -x * sin(rotY) + z * cos(rotY)
                    let y2 = y * cos(tilt) - z1 * sin(tilt)
                    let z2 = y * sin(tilt) + z1 * cos(tilt)
                    let persp = 3.2 / (3.2 + z2)
                    projected.append((cx + x1 * radius * persp, cy + y2 * radius * persp,
                                      z2, persp, p.size))
                }
                for q in projected.sorted(by: { $0.z > $1.z }) {
                    let depth = (1 - q.z) / 2
                    let mix = pow(depth, 1.6)
                    let r = max(0.5, q.size * q.persp * (0.75 + depth * 0.65))
                    let color = theme.muted.blended(with: theme.accent, fraction: mix)
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r,
                                                    width: r * 2, height: r * 2)),
                             with: .color(color.opacity(0.16 + depth * 0.78)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private extension Color {
    func blended(with other: Color, fraction: Double) -> Color {
        let a = UIColor(self), b = UIColor(other)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let f = CGFloat(min(1, max(0, fraction)))
        return Color(red: Double(r1 + (r2 - r1) * f),
                     green: Double(g1 + (g2 - g1) * f),
                     blue: Double(b1 + (b2 - b1) * f))
    }
}
