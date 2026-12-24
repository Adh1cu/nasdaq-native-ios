import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

enum ImportMode { case full, calibrate }

/// 视频/截图导入向导（对齐网页版三步 + 校准单步）：
/// 录屏滑过持仓/计划页选视频即可，抽帧 Vision OCR + 字段投票；
/// 截图多选同样走。结果只读卡片，缺字段给「补截这张」精确指引，不让用户填数字。
struct ImportView: View {
    var mode: ImportMode
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    enum Step: Equatable { case holdings, plans, confirm, calibrate, calConfirm, newPlan }
    @State private var step: Step = .holdings
    @State private var holdingsResult = ParseResult()
    @State private var plansResult = ParseResult()
    @State private var busyText: String?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var supplement: (kind: OCRKind, code: String?)?
    @State private var calJoin: [String: Bool] = [:]
    @State private var joinedNew: [String] = []
    @State private var showPicker = false
    @State private var pickerKind: OCRKind? = .holdings

    var body: some View {
        PageScroll {
            switch step {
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
        .navigationTitle(mode == .calibrate ? "截图校准" : "导入")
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
                      maxSelectionCount: 12, matching: .any(of: [.images, .videos]))
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            let kind = pickerKind
            pickerItems = []
            Task { await handlePicked(items, kind: kind) }
        }
    }

    // MARK: - 步骤页
    private var holdingsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepDots(1)
            Text("截持仓").font(theme.displayFont(size: 28))
            Text("录一段视频：在支付宝「基金 → 持有」从上滑到底，持仓别截断；或多选持仓列表截图。视频里顺带滑过计划页的话，下一步自动跳过。")
                .foregroundStyle(theme.muted)
            uploadButton("选择录屏视频或截图", kind: nil)
            ParticleSphere().frame(height: 220)
        }
    }

    private var plansStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepDots(2)
            Text("截计划").font(theme.displayFont(size: 28))
            Text("支付宝「持有 → 买卖计划」，截全每条计划，买入金额别截断。")
                .foregroundStyle(theme.muted)
            HStack(alignment: .top, spacing: 12) {
                Text("!").font(.headline).foregroundStyle(theme.amberText)
                    .frame(width: 26, height: 26)
                    .background(theme.amberBg, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("已暂停的计划也要截").font(.headline)
                    Text("别只截正在扣款的。漏截暂停计划，投入金额会算错。")
                        .font(.subheadline).foregroundStyle(theme.muted)
                }
            }
            .padding(16)
            .background(theme.amberBg, in: RoundedRectangle(cornerRadius: 20))
            uploadButton("选择录屏视频或截图", kind: .plans)
            Button("跳过") { step = .confirm }
                .foregroundStyle(theme.accent)
            ParticleSphere().frame(height: 200)
        }
    }

    private var calibrateStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("截持仓，校准份额").font(theme.displayFont(size: 28))
            Text("支付宝「基金 → 持有」，截全全部持仓，别截断；也可以录一段滑到底的视频。只更新金额和份额，计划不动。")
                .foregroundStyle(theme.muted)
            uploadButton("选择录屏视频或截图", kind: .holdings)
            ParticleSphere().frame(height: 200)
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
            Text("\(joinedNew.map { store.fund($0).name }.joined(separator: "、")) 已加入持仓。再补一张计划页：支付宝「持有 → 买卖计划」，买入金额别截断。")
                .foregroundStyle(theme.muted)
            uploadButton("选择录屏视频或截图", kind: .plans)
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

    private func uploadButton(_ title: String, kind: OCRKind?) -> some View {
        Button {
            pickerKind = kind
            showPicker = true
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "video.badge.plus")
                    .font(.system(size: 30))
                Text(title).font(.headline)
                Text("视频抽帧识别 · 截图可多选").font(.caption)
            }
            .foregroundStyle(theme.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28)
                .strokeBorder(theme.accentBorder, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        }
        .disabled(busyText != nil)
    }

    // MARK: - 确认页（全量导入）
    private var confirmCodes: [String] {
        Array(Set(holdingsResult.holdings.keys).union(plansResult.plans.keys))
            .sorted {
                let a = holdingsResult.holdings[$0]?.amount?.value ?? -1
                let b = holdingsResult.holdings[$1]?.amount?.value ?? -1
                return a != b ? a > b : $0 < $1
            }
    }

    private var confirmStep: some View {
        let codes = confirmCodes
        let sum = codes.reduce(0.0) { $0 + (holdingsResult.holdings[$1]?.amount?.value ?? 0) }
        let totalOff = holdingsResult.total.map {
            sum > 0 && (sum < $0.value * 0.99 || sum > $0.value * 1.01)
        } ?? false
        return VStack(alignment: .leading, spacing: 14) {
            stepDots(3)
            Text("看结果").font(theme.displayFont(size: 28))
            Text(codes.isEmpty ? "没识别到，重新截。"
                 : "识别到 \(codes.count) 只。没截全的按卡片提示补。")
                .foregroundStyle(theme.muted)
            if totalOff {
                guideRow(text: "持仓没截全。支付宝「基金 → 持有」，截全全部持仓，别截断。",
                         kind: .holdings, code: nil)
            }
            ForEach(codes, id: \.self) { code in
                confirmCard(code)
            }
            Text("待确认保存后在主页填。").font(.subheadline).foregroundStyle(theme.muted)
            HStack(spacing: 12) {
                Button("重截") {
                    holdingsResult = ParseResult(); plansResult = ParseResult()
                    step = .holdings
                }
                .buttonStyle(.bordered)
                Button("保存") { saveFullImport(codes) }
                    .buttonStyle(AccentButtonStyle(theme: theme))
                    .disabled(codes.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func confirmCard(_ code: String) -> some View {
        let h = holdingsResult.holdings[code]
        let p = plansResult.plans[code]
        let holdIssue = h?.amount == nil || h?.amount?.flag != ""
            || h?.profit == nil || h?.profit?.flag != ""
        let planIssue = p?.plan == nil || p?.plan?.flag != ""
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(store.fund(code).name).font(.headline)
                HStack(spacing: 18) {
                    fieldCell("金额", h?.amount.map { Fmt.money($0.value) })
                    fieldCell("收益", h?.profit.map { Fmt.smoney($0.value) },
                              color: h?.profit.map {
                                  Palette(theme: theme, intl: store.user.upDownIntl)
                                      .trend($0.value)
                              })
                    fieldCell("计划", p?.plan.map { "¥\(Fmt.daily($0.value).dropFirst())" })
                }
                if let why = [h?.amount?.why, h?.profit?.why, p?.plan?.why]
                    .compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    Text(why).font(.caption).foregroundStyle(theme.amberText)
                }
                if holdIssue {
                    guideRow(text: "没看清。支付宝「基金 → 持有」，滑到\(store.fund(code).name)，金额和收益别截断。",
                             kind: .holdings, code: code)
                }
                if planIssue {
                    guideRow(text: "没截到。支付宝「持有 → 买卖计划」，滑到\(store.fund(code).name)，买入金额别截断。",
                             kind: .plans, code: code)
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

    private func guideRow(text: String, kind: OCRKind, code: String?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(text).font(.subheadline).foregroundStyle(theme.muted)
            Spacer()
            Button("补截这张") {
                supplement = (kind, code)
                pickerKind = kind
                showPicker = true
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(theme.accent)
            .disabled(busyText != nil)
        }
        .padding(12)
        .background(theme.amberBg, in: RoundedRectangle(cornerRadius: 16))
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
                Text("没识别到持仓，换一张清晰的截图或视频再试。")
                    .foregroundStyle(theme.muted)
            }
            if !missed.isEmpty {
                Text("没截到的 \(missed.count) 只保持原样：\(missed.map { store.fund($0.code).name }.joined(separator: "、"))。")
                    .foregroundStyle(theme.muted)
            }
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
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(store.fund(code).name).font(.headline)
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

    private func handlePicked(_ items: [PhotosPickerItem], kind: OCRKind?) async {
        busyText = "识别中…"
        defer { busyText = nil }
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

    private func applyOutcome(_ outcome: MediaOCR.Outcome, kind: OCRKind?) {
        if let sup = supplement {
            supplement = nil
            if sup.kind == .holdings {
                let codes = sup.code.map { [$0] } ?? Array(outcome.holdings.holdings.keys)
                for code in codes {
                    guard let got = outcome.holdings.holdings[code] else { continue }
                    var cur = holdingsResult.holdings[code] ?? ParsedHolding()
                    if let amount = got.amount { cur.amount = amount }
                    if let profit = got.profit { cur.profit = profit }
                    holdingsResult.holdings[code] = cur
                }
                if holdingsResult.total == nil { holdingsResult.total = outcome.holdings.total }
            } else {
                let codes = sup.code.map { [$0] } ?? Array(outcome.plans.plans.keys)
                for code in codes {
                    guard let got = outcome.plans.plans[code] else { continue }
                    var cur = plansResult.plans[code] ?? ParsedPlan()
                    if let plan = got.plan { cur.plan = plan }
                    if let periods = got.periods { cur.periods = periods }
                    if let cum = got.cum { cur.cum = cum }
                    plansResult.plans[code] = cur
                }
            }
            step = .confirm
            return
        }
        switch step {
        case .holdings:
            holdingsResult = outcome.holdings
            if !outcome.plans.plans.isEmpty {
                plansResult = outcome.plans
                step = .confirm
            } else {
                step = .plans
            }
        case .plans:
            plansResult = OCRParser.merge([plansResult, outcome.plans], kind: .plans)
            step = .confirm
        case .calibrate:
            holdingsResult = outcome.holdings
            calJoin = [:]
            step = .calConfirm
        case .newPlan:
            for code in joinedNew {
                guard let idx = store.user.holdings.firstIndex(where: { $0.code == code }),
                      let got = outcome.plans.plans[code] else { continue }
                if let plan = got.plan { store.user.holdings[idx].plan = plan.value }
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
        case .holdings:
            return ("录屏滑持仓", "支付宝「基金 → 持有」从上滑到底，顺带滑过「买卖计划」", 0.25)
        case .plans:
            return ("录屏滑计划", "支付宝「持有 → 买卖计划」滑到底，已暂停的计划也要滑到", 0.5)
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
        ImportGuide.shared.start(modeName: mode == .calibrate ? "截图校准" : "导入",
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
    private func saveFullImport(_ codes: [String]) {
        store.user.holdings = codes.map { code in
            var h = Holding(code: code)
            h.amount = holdingsResult.holdings[code]?.amount?.value ?? 0
            h.profit = holdingsResult.holdings[code]?.profit?.value ?? 0
            h.cost = h.amount - h.profit
            if let nav = store.fund(code).nav, nav > 0, h.amount > 0 {
                h.shares = h.amount / nav
            }
            h.plan = plansResult.plans[code]?.plan?.value ?? 0
            h.periods = plansResult.plans[code]?.periods.map { Int($0.value) }
            h.cum = plansResult.plans[code]?.cum?.value
            return h
        }
        store.user.lastCalibratedAt = ISO8601DateFormatter().string(from: Date())
        store.saveUser()
        store.recordSnapshot()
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
