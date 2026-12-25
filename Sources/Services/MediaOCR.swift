import Foundation
import Vision
import AVFoundation
import CoreImage
import UIKit

/// 媒体识别：截图走 Vision 两路（原图 + 对比增强）投票，认不全再加放大路。
/// 视频先拼长图后识别（参考 ScrollCap 的 Vision 配准拼接思路，MIT）：
/// 密集抽帧（约每 0.25 秒一帧的缩略图）→ 帧差去重 + 清晰度过滤选关键帧
/// → 丢弃尾部控制中心等场景突变帧 → VNTranslationalImageRegistrationRequest
/// 对齐关键帧拼成长图（对不上的帧另起一段，如切到已暂停页签）
/// → 长图切片 OCR 为主路（另加第一关键帧整帧覆盖页眉总金额/待确认）。
/// 鲁棒性分级兜底（2026-12-25 扰动验证：变速/裁剪/加噪/模糊/掐头）：
/// 认不全（缺字段/warn/bad/持仓合计与总金额对不上/计划数少于页眉计数）
/// 或无锚点（总金额/计划计数没读到，无法证明没吞整只）时逐级补认——
/// 隔帧关键帧 → 剩余关键帧 → 对比增强路 → 未选探针帧 → 探针错位帧；
/// 每级每 4 路查一次，干净且有锚点就停。正常手速不要求用户放慢，
/// 主路干净时零补认保速度，兜底只在本来就要报错时才花时间。
/// 收益符号逐路用该路图片的像素颜色校验（红=正、绿=负）。
enum MediaOCR {

    struct Outcome {
        var holdings: ParseResult
        var plans: ParseResult
        var framesUsed: Int
    }

    /// 识别一组图片；kind 决定按持仓还是计划解析，both 时两类都解析
    static func recognizeImages(_ images: [CGImage], kind: OCRKind?,
                                expectedCodes: Set<String> = [],
                                progress: @escaping (String) -> Void) async -> Outcome {
        var holdingPasses: [ParseResult] = []
        var planPasses: [ParseResult] = []
        for (i, image) in images.enumerated() {
            progress(images.count > 1 ? "识别第 \(i + 1)/\(images.count) 张…" : "识别中…")
            let passes = await recognizeOne(image)
            for words in passes {
                if kind == nil || kind == .holdings {
                    var pass = OCRParser.parsePass(words: words, kind: .holdings)
                    // 每路用自己那张图校颜色（bbox 与该图坐标系一致）
                    if kind != .plans {
                        var one = [pass]
                        colorSignCheck(passes: &one, image: image)
                        pass = one[0]
                    }
                    holdingPasses.append(pass)
                }
                if kind == nil || kind == .plans {
                    planPasses.append(OCRParser.parsePass(words: words, kind: .plans))
                }
            }
        }
        func merged() -> Outcome {
            Outcome(holdings: OCRParser.merge(holdingPasses, kind: .holdings),
                    plans: OCRParser.merge(planPasses, kind: .plans),
                    framesUsed: images.count)
        }
        // 截图兜底：认不全或无锚点再跑放大路（小字/糊图时 Vision 更稳）
        if incomplete(merged(), kind: kind, expectedCodes: expectedCodes) || unanchored(merged(), kind: kind) {
            for (i, image) in images.enumerated() {
                progress(images.count > 1 ? "放大补认第 \(i + 1)/\(images.count) 张…" : "放大补认…")
                guard let big = upscaled(image) else { continue }
                let words = await visionWords(big)
                if kind == nil || kind == .holdings {
                    var pass = OCRParser.parsePass(words: words, kind: .holdings)
                    if kind != .plans {
                        var one = [pass]
                        colorSignCheck(passes: &one, image: image)
                        pass = one[0]
                    }
                    holdingPasses.append(pass)
                }
                if kind == nil || kind == .plans {
                    planPasses.append(OCRParser.parsePass(words: words, kind: .plans))
                }
                if !incomplete(merged(), kind: kind, expectedCodes: expectedCodes),
                   !unanchored(merged(), kind: kind) { break }
            }
        }
        return merged()
    }

    /// 放大 1.6 倍（宽度封顶 2400 防内存爆）
    private static func upscaled(_ image: CGImage) -> CGImage? {
        let scale = min(1.6, 2400.0 / Double(max(1, image.width)))
        guard scale > 1.05 else { return nil }
        let width = Int(Double(image.width) * scale)
        let height = Int(Double(image.height) * scale)
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    // MARK: - 视频：密集抽帧 → 关键帧 → 先拼长图 → 切片 OCR（主路）

    static func recognizeVideo(url: URL, kind: OCRKind?,
                               expectedCodes: Set<String> = [],
                               progress: @escaping (String) -> Void) async -> Outcome {
        progress("抽帧中…")
        let probes = await extractProbes(url: url)
        guard !probes.isEmpty else {
            return Outcome(holdings: ParseResult(), plans: ParseResult(), framesUsed: 0)
        }
        let keyIndices = dropTailScene(probes, selectKeyframes(probes))
        let keyTimes = keyIndices.map { probes[$0].time }
        let keyframes = await extractFrames(url: url, times: keyTimes,
                                            maxSize: CGSize(width: 1206, height: 2622))
            .map { $0.image }
        guard !keyframes.isEmpty else {
            return Outcome(holdings: ParseResult(), plans: ParseResult(), framesUsed: 0)
        }

        var holdingPasses: [ParseResult] = []
        var planPasses: [ParseResult] = []
        var seen = Set<String>()
        func addPass(_ words: [OCRWord], image: CGImage) {
            let signature = words.map(\.text).joined(separator: "|")
            if seen.contains(signature) { return }
            seen.insert(signature)
            if kind == nil || kind == .holdings {
                var pass = OCRParser.parsePass(words: words, kind: .holdings)
                if kind != .plans {
                    var one = [pass]
                    colorSignCheck(passes: &one, image: image)
                    pass = one[0]
                }
                holdingPasses.append(pass)
            }
            if kind == nil || kind == .plans {
                planPasses.append(OCRParser.parsePass(words: words, kind: .plans))
            }
        }
        func merged() -> Outcome {
            Outcome(holdings: OCRParser.merge(holdingPasses, kind: .holdings),
                    plans: OCRParser.merge(planPasses, kind: .plans),
                    framesUsed: keyframes.count)
        }

        // 主路一：第一关键帧整帧（页眉总金额/待确认只在整帧里，长图裁掉了）
        progress("识别中…")
        addPass(await visionWords(keyframes[0]), image: keyframes[0])

        // 主路二：先拼长图再切片识别，被屏幕切开的卡片在长图里是完整的。
        // 识别路数从关键帧数（约 20）降到切片数（约 4–8），速度接近截图。
        var stitched = false
        if keyframes.count > 1 {
            progress("拼接长图…")
            let segments = await stitchSegments(keyframes)
            stitched = !segments.isEmpty
            let chunks = segments.flatMap {
                sliceLongImage($0, screenHeight: keyframes[0].height)
            }
            for (i, chunk) in chunks.enumerated() {
                progress("识别长图 \(i + 1)/\(chunks.count)…")
                addPass(await visionWords(chunk), image: chunk)
            }
        }

        // 分级兜底：每级每 4 路查一次，干净且有锚点就停，不白跑。
        // 无锚点（页眉被掐头/没读到）只强制关键帧全覆盖（even+odd），
        // 更深层只认硬不全——否则锚点永远缺失时会把所有层跑满白等。
        func clean() -> Bool {
            !incomplete(merged(), kind: kind, expectedCodes: expectedCodes) && !unanchored(merged(), kind: kind)
        }
        func runTier(_ images: [CGImage], _ label: String,
                     enhanced: Bool = false) async {
            var added = 0
            for (n, image) in images.enumerated() {
                progress("\(label) \(n + 1)/\(images.count)…")
                let target = enhanced ? (contrastEnhanced(image) ?? image) : image
                addPass(await visionWords(target), image: image)
                added += 1
                if added % 4 == 0, clean() { break }
            }
        }
        if keyframes.count > 1,
           !stitched || incomplete(merged(), kind: kind, expectedCodes: expectedCodes)
               || unanchored(merged(), kind: kind) {
            let even = stride(from: 2, to: keyframes.count, by: 2).map { keyframes[$0] }
            await runTier(even, "补认关键帧")
        }
        if keyframes.count > 1, !clean() {
            let odd = stride(from: 1, to: keyframes.count, by: 2).map { keyframes[$0] }
            await runTier(odd, "补认关键帧")
        }
        // 对比增强路：加噪/模糊/低对比时原图路读错，增强路常能读对
        if incomplete(merged(), kind: kind, expectedCodes: expectedCodes) {
            await runTier(keyframes, "增强补认", enhanced: true)
        }
        // 加密探针帧：关键帧选择跳过的帧（快滑时某张卡只在这些帧里完整）
        if incomplete(merged(), kind: kind, expectedCodes: expectedCodes) {
            let keySet = Set(keyIndices)
            let rest = probes.indices.filter { !keySet.contains($0) }
                .sorted { probes[$0].sharpness > probes[$1].sharpness }
                .prefix(24)
            let dense = await extractFrames(
                url: url, times: rest.map { probes[$0].time },
                maxSize: CGSize(width: 1206, height: 2622)).map { $0.image }
            if !dense.isEmpty { await runTier(dense, "加密补认") }
        }
        // 错位帧：探针时间中点再抽（2 倍速滑时卡片可能整张落在探针缝里）
        if incomplete(merged(), kind: kind, expectedCodes: expectedCodes), probes.count > 1 {
            var mids = zip(probes, probes.dropFirst()).map { ($0.time + $1.time) / 2 }
            if mids.count > 16 {
                let step = Double(mids.count - 1) / 15.0
                mids = (0..<16).map { mids[Int((Double($0) * step).rounded())] }
            }
            let offset = await extractFrames(
                url: url, times: mids,
                maxSize: CGSize(width: 1206, height: 2622)).map { $0.image }
            if !offset.isEmpty { await runTier(offset, "错位补认") }
        }

        return merged()
    }

    /// 硬不全判定：缺字段/warn/bad 任一即补认；持仓另查合计与总金额
    /// （合计偏小=拼接吞了整只，只查已认出基金的字段会对缺整只全盲，
    /// 真机完整视频只认 6 只且不自救的根因）；计划另查只数与页眉计数
    /// 锚点（进行中+已暂停，整只被吞且其余干净时靠它发现）。
    /// 合计容差 0.5%：金额与总金额同为分币精确值，实测合计与总金额
    /// 严丝合缝，1% 会放过占比小的整只缺失。
    private static func incomplete(_ outcome: Outcome, kind: OCRKind?,
                                   expectedCodes: Set<String> = []) -> Bool {
        // kind 未指定时两类都认，任一类认全即不兜底
        if kind == nil {
            return incomplete(outcome, kind: .holdings, expectedCodes: expectedCodes)
                && incomplete(outcome, kind: .plans, expectedCodes: expectedCodes)
        }
        // 跨步锚点：上一步已认出的代码这一步必须齐（计划页计数锚点
        // 把已暂停(1)读成(0)时，靠持仓的 9 只代码才发现吞了暂停计划）
        let gotCodes = kind == .holdings
            ? Set(outcome.holdings.holdings.keys) : Set(outcome.plans.plans.keys)
        if !expectedCodes.isSubset(of: gotCodes) { return true }
        if kind == .holdings {
            let hs = outcome.holdings.holdings
            if hs.isEmpty { return true }
            for h in hs.values {
                guard let amount = h.amount, let profit = h.profit else { return true }
                if amount.flag != "" { return true }
                // 颜色修正的 warn 是确定性结论，补认多少路都清不掉，不触发
                if profit.flag != "", !profit.why.contains("颜色") { return true }
            }
            // total 缺失只算无锚点（强制关键帧全覆盖），不算硬不全，
            // 否则掐头视频会把深层兜底全跑满；total 判坏/合计对不上才硬补
            if let total = outcome.holdings.total {
                if total.flag == "bad" || total.value <= 0 { return true }
                let sum = hs.values.reduce(0.0) { $0 + ($1.amount?.value ?? 0) }
                if abs(sum - total.value) > total.value * 0.005 { return true }
            }
        }
        if kind == .plans {
            let ps = outcome.plans.plans
            if ps.isEmpty { return true }
            for p in ps.values {
                guard let plan = p.plan, let periods = p.periods,
                      let cum = p.cum else { return true }
                if plan.flag != "" || periods.flag != ""
                    || cum.flag != "" { return true }
            }
            // 只数少于页眉计数=吞了整只；多于计数多半锚点误读，不触发
            if let expected = outcome.plans.expectedPlans,
               ps.count < expected { return true }
        }
        return false
    }

    /// 无锚点：总金额/计划计数没读到，字段再干净也证明不了没吞整只。
    /// 只强制关键帧全覆盖补认，不进更深层（锚点缺失时深层永远停不下）。
    private static func unanchored(_ outcome: Outcome, kind: OCRKind?) -> Bool {
        if kind == nil {
            return unanchored(outcome, kind: .holdings)
                && unanchored(outcome, kind: .plans)
        }
        if kind == .holdings { return outcome.holdings.total == nil }
        return outcome.plans.expectedPlans == nil
    }

    /// 丢弃尾部场景突变帧：停录屏时滑出的控制中心与支付宝页帧差巨大、
    /// 亮度也明显偏离全片中位数。这类帧清晰度最高反而会被选为关键帧，
    /// 白跑识别还可能污染投票。只截尾部一小段，防误截正常内容。
    private static func dropTailScene(_ probes: [FrameProbe], _ keys: [Int]) -> [Int] {
        guard keys.count > 2 else { return keys }
        let means = probes.map(\.mean).sorted()
        let median = means[means.count / 2]
        for pos in 1..<keys.count {
            let a = probes[keys[pos - 1]], b = probes[keys[pos]]
            if meanAbsDiff(a.grid, b.grid) > 0.18,
               abs(b.mean - median) > 0.12,
               keys.count - pos <= max(2, keys.count / 3) {
                return Array(keys[..<pos])
            }
        }
        return keys
    }

    /// 一帧的轻量探针：内容区灰度网格（帧差）+ 拉普拉斯方差（清晰度）
    private struct FrameProbe {
        var time: Double
        var grid: [Float]        // 48×96 亮度 0...1
        var sharpness: Double
        var mean: Double         // 内容区平均亮度，尾部场景突变判定用
    }

    /// 密集抽缩略图探针：约每 0.25 秒一帧，上限 160 帧（约 40 秒），内存只存网格
    private static func extractProbes(url: URL) async -> [FrameProbe] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return [] }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return [] }
        let count = min(160, max(8, Int(seconds / 0.25)))
        let times = (0..<count).map { seconds * (Double($0) + 0.5) / Double(count) }
        let thumbs = await extractFrames(url: url, times: times,
                                         maxSize: CGSize(width: 302, height: 656))
        var probes: [FrameProbe] = []
        for thumb in thumbs {
            guard let content = contentCrop(thumb.image),
                  let grid = grayGrid(content, width: 48, height: 96) else { continue }
            probes.append(FrameProbe(
                time: thumb.time, grid: grid,
                sharpness: laplacianVariance(grid, width: 48, height: 96),
                mean: Double(grid.reduce(0, +)) / Double(max(1, grid.count))))
        }
        return probes
    }

    /// 按时间点抽帧，时间与帧成对返回（丢帧不串位）
    private static func extractFrames(url: URL, times: [Double],
                                      maxSize: CGSize) async -> [(time: Double, image: CGImage)] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.maximumSize = maxSize
        var frames: [(time: Double, image: CGImage)] = []
        for t in times {
            let time = CMTime(seconds: t, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                frames.append((time: t, image: image))
            }
        }
        return frames
    }

    /// 选关键帧：内容变化够大或时间够久就收一帧，窗口内只留最清晰的那张。
    /// 静止画面帧差≈0 不重复收；滑动糊帧被同窗口的清晰帧顶掉。
    private static func selectKeyframes(_ probes: [FrameProbe]) -> [Int] {
        guard probes.count > 1 else { return probes.isEmpty ? [] : [0] }
        var selected: [Int] = []
        // 第一帧通常是静止的页首；若明显糊而第二帧清晰则用第二帧
        var anchor = (probes[1].sharpness > probes[0].sharpness * 2) ? 1 : 0
        selected.append(anchor)
        var i = anchor + 1
        while i < probes.count {
            let changed = meanAbsDiff(probes[i].grid, probes[anchor].grid) >= 0.035
            let waited = i - anchor >= 5          // 约 1.25 秒兜底收一帧
            if changed || waited || i == probes.count - 1 {
                // 窗口 (anchor, i] 里挑最清晰的，但必须是内容已明显变化的帧，
                // 否则慢滑时窗口首帧最清晰却几乎没动，会把进度整段跳过
                let candidates = ((anchor + 1)...i).filter {
                    meanAbsDiff(probes[$0].grid, probes[anchor].grid) >= 0.012
                }
                if let best = candidates.max(by: { probes[$0].sharpness < probes[$1].sharpness }) {
                    selected.append(best)
                    anchor = best
                    i = anchor + 1
                    continue
                }
                if i == probes.count - 1 { break }
                anchor = i
                i += 1
                continue
            }
            i += 1
        }
        // 关键帧封顶防 OCR 耗时失控：超了就等距抽稀，首尾保留
        if selected.count > 24 {
            let step = Double(selected.count - 1) / 23.0
            var thinned: [Int] = []
            for k in 0..<24 {
                let idx = selected[Int((Double(k) * step).rounded())]
                if thinned.last != idx { thinned.append(idx) }
            }
            selected = thinned
        }
        return selected
    }

    // MARK: - 长图拼接（Vision 配准对齐 + 重叠区校验，分段）

    /// 关键帧内容区逐帧对齐，只把新露出的底部条带接上去，拼成分段长图。
    /// 参考帧始终是上次成功拼接的帧：中间跳过的糊帧/小位移帧不打断链条。
    /// 对不上（切页签、往回滑、大跳跃）的帧另起一段整帧入图，不硬拼——
    /// 硬拼会把周期性卡片版式错位一卡、重复或吞掉标题（本地录屏实测）。
    /// 位移封顶 0.65 个内容区：关键帧间隔约 0.25 秒，正常手速一帧滚不了
    /// 那么多，超了多半是版式周期造成的假匹配。
    private static func stitchSegments(_ keyframes: [CGImage]) async -> [CGImage] {
        let contents = keyframes.compactMap { contentCrop($0) }
        guard let first = contents.first else { return [] }
        let width = first.width
        let contentH = first.height
        let maxTotalH = 15000
        var segments: [CGImage] = []
        var strips: [(image: CGImage, dy: Int)] = [(first, contentH)]
        var totalH = contentH
        var ref = 0
        func closeSegment() {
            if let image = renderStrips(strips, width: width,
                                         contentH: contentH, totalH: totalH) {
                segments.append(image)
            }
        }
        for idx in 1..<contents.count {
            let cur = contents[idx]
            guard cur.width == width, cur.height == contentH else { continue }
            let offset = await scrollOffset(reference: contents[ref], target: cur)
            // 几乎没滚（静止/重复帧）：跳过，不另起段
            if offset.rawDy < Int(Double(contentH) * 0.02), offset.err <= 0.08 {
                continue
            }
            if let dy = offset.dy, dy <= Int(Double(contentH) * 0.65),
               totalH + dy <= maxTotalH {
                strips.append((cur, dy))
                totalH += dy
                ref = idx
                continue
            }
            closeSegment()
            strips = [(cur, contentH)]
            totalH = contentH
            ref = idx
        }
        closeSegment()
        return segments
    }

    private static func renderStrips(_ strips: [(image: CGImage, dy: Int)],
                                     width: Int, contentH: Int,
                                     totalH: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: totalH,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: totalH))
        var topOffset = 0
        for strip in strips {
            // 取该帧底部 dy 高的条带（段首帧 dy=整高）；CGContext 原点左下，y 换算
            let srcRect = CGRect(x: 0, y: contentH - strip.dy, width: width, height: strip.dy)
            if let piece = strip.image.cropping(to: srcRect) {
                let destY = totalH - topOffset - strip.dy
                ctx.draw(piece, in: CGRect(x: 0, y: destY, width: width, height: strip.dy))
            }
            topOffset += strip.dy
        }
        return ctx.makeImage()
    }

    /// 内容滚动了多少像素（向上滚为正）。Vision 配准给位移量，
    /// 再用重叠区像素差校验方向并逐行微调；配准不可用/误差大时退行剖面搜索。
    /// 误差阈值 0.04：裁掉吸顶栏后真拼接误差 ≤0.03、误拼 ≥0.048，
    /// 分界清晰（2026-12-25 本地 4 段视频实测）；旧 0.06 是吸顶栏
    /// 没裁干净时贴线放行正确拼接的妥协，也放行了吞行假匹配。
    /// dy 为 nil 表示对不上；rawDy/err 供调用方区分小位移与场景切换。
    private static func scrollOffset(reference: CGImage, target: CGImage)
        async -> (dy: Int?, rawDy: Int, err: Double) {
        let gridW = 48, gridH = 384
        guard let refGrid = grayGrid(reference, width: gridW, height: gridH),
              let tgtGrid = grayGrid(target, width: gridW, height: gridH)
        else { return (nil, 0, 1) }
        func forwardError(_ dyRows: Int) -> Double {
            overlapError(refGrid, tgtGrid, dyRows: dyRows, width: gridW, height: gridH)
        }
        func backwardError(_ dyRows: Int) -> Double {
            overlapError(tgtGrid, refGrid, dyRows: dyRows, width: gridW, height: gridH)
        }
        var bestRows: Int?
        var bestErr = Double.greatestFiniteMagnitude
        if let dyPx = await registrationOffset(reference: reference, target: target) {
            let dyRows = Int((dyPx / Double(reference.height) * Double(gridH)).rounded())
            // 配准值附近逐行微调，取重叠误差最小的
            for cand in max(2, dyRows - 8)...(dyRows + 8)
            where cand < Int(Double(gridH) * 0.9) {
                let err = forwardError(cand)
                if err < bestErr { bestErr = err; bestRows = cand }
            }
        }
        if bestRows == nil || bestErr > 0.04 {
            // 行剖面全搜索兜底：粗搜步长 4 行，再逐行微调
            bestErr = Double.greatestFiniteMagnitude
            bestRows = nil
            for cand in stride(from: 4, to: Int(Double(gridH) * 0.85), by: 4) {
                let err = forwardError(cand)
                if err < bestErr { bestErr = err; bestRows = cand }
            }
            if let coarse = bestRows {
                for cand in max(2, coarse - 4)...min(Int(Double(gridH) * 0.9), coarse + 4) {
                    let err = forwardError(cand)
                    if err < bestErr { bestErr = err; bestRows = cand }
                }
            }
        }
        guard let rows = bestRows else { return (nil, 0, 1) }
        let rawDy = Int((Double(rows) / Double(gridH) * Double(reference.height)).rounded())
        // 反向滚动（往回滑）不拼接；误差超阈值视为对不上
        if bestErr > 0.04 || backwardError(rows) < bestErr - 0.01 {
            return (nil, rawDy, bestErr)
        }
        return (min(rawDy, Int(Double(reference.height) * 0.92)), rawDy, bestErr)
    }

    /// Vision 平移配准（ScrollCap 同款）：返回位移量（像素，reference 尺寸系）
    private static func registrationOffset(reference: CGImage, target: CGImage) async -> Double? {
        guard let refSmall = resized(reference, width: 402),
              let tgtSmall = resized(target, width: 402) else { return nil }
        let scale = Double(reference.height) / Double(refSmall.height)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNTranslationalImageRegistrationRequest(
                    targetedCGImage: tgtSmall, options: [:])
                let handler = VNImageRequestHandler(cgImage: refSmall, options: [:])
                do {
                    try handler.perform([request])
                    let obs = request.results?.first as? VNImageTranslationAlignmentObservation
                    if let ty = obs?.alignmentTransform.ty {
                        continuation.resume(returning: abs(Double(ty)) * scale)
                    } else {
                        continuation.resume(returning: nil)
                    }
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// 长图切片 OCR：片高约 1.1 个内容区、步进 0.62 片高，重叠保证每张卡有完整的一片
    private static func sliceLongImage(_ image: CGImage, screenHeight: Int) -> [CGImage] {
        let chunkH = min(image.height, Int(Double(screenHeight) * 0.86))
        guard chunkH > 0 else { return [image] }
        if image.height <= chunkH { return [image] }
        let step = max(1, Int(Double(chunkH) * 0.62))
        var chunks: [CGImage] = []
        var y = 0
        while y < image.height {
            let h = min(chunkH, image.height - y)
            if let piece = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: h)) {
                chunks.append(piece)
            }
            if y + h >= image.height { break }
            y += step
            if y + chunkH > image.height { y = image.height - chunkH }
        }
        return chunks
    }

    // MARK: - 图像小工具

    /// 内容区裁剪：去掉顶部固定栏+吸顶栏（约 20%）和底部导航（约 10%）。
    /// 只裁 12% 时「我的持有/全部」吸顶栏留在内容区不动，给小位移提供
    /// 强别名，dy 被低估 1–2 个行周期、长图吞行（2026-12-25 本地实证：
    /// 裁 20% 后丢行视频长图恢复完整、拼接误差 0.045→0.024）；
    /// 页眉信息由第一关键帧整帧 OCR 覆盖
    private static func contentCrop(_ image: CGImage) -> CGImage? {
        let top = Int(Double(image.height) * 0.20)
        let height = Int(Double(image.height) * 0.70)
        guard height > 0 else { return nil }
        return image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height))
    }

    private static func grayGrid(_ image: CGImage, width: Int, height: Int) -> [Float]? {
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // CGContext 绘制后内存行序自上而下（与 colorSignCheck 同一假设）
        var grid = [Float](repeating: 0, count: width * height)
        for row in 0..<height {
            for col in 0..<width {
                let o = (row * width + col) * 4
                let lum = 0.299 * Float(pixels[o]) + 0.587 * Float(pixels[o + 1])
                    + 0.114 * Float(pixels[o + 2])
                grid[row * width + col] = lum / 255.0
            }
        }
        return grid
    }

    private static func meanAbsDiff(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var sum = 0.0
        for i in a.indices { sum += Double(abs(a[i] - b[i])) }
        return sum / Double(a.count)
    }

    /// 拉普拉斯方差：越清晰越大，运动模糊会明显压低
    private static func laplacianVariance(_ grid: [Float], width: Int, height: Int) -> Double {
        guard width > 2, height > 2, grid.count == width * height else { return 0 }
        var mean = 0.0
        var count = 0
        var values: [Double] = []
        values.reserveCapacity((width - 2) * (height - 2))
        for row in 1..<(height - 1) {
            for col in 1..<(width - 1) {
                let i = row * width + col
                let lap = Double(grid[i - width] + grid[i + width]
                                 + grid[i - 1] + grid[i + 1] - 4 * grid[i])
                values.append(lap)
                mean += lap
                count += 1
            }
        }
        guard count > 0 else { return 0 }
        mean /= Double(count)
        var variance = 0.0
        for v in values { variance += (v - mean) * (v - mean) }
        return variance / Double(count)
    }

    /// 重叠区误差：reference 下移 dyRows 后与 target 对齐部分的平均亮度差
    private static func overlapError(_ ref: [Float], _ tgt: [Float], dyRows: Int,
                                     width: Int, height: Int) -> Double {
        guard dyRows > 0, dyRows < height else { return 1 }
        var sum = 0.0
        var count = 0
        for row in dyRows..<height {
            let refBase = row * width
            let tgtBase = (row - dyRows) * width
            for col in 0..<width {
                sum += Double(abs(ref[refBase + col] - tgt[tgtBase + col]))
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 1
    }

    private static func resized(_ image: CGImage, width: Int) -> CGImage? {
        guard image.width > width else { return image }
        let height = max(1, image.height * width / image.width)
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    // MARK: - Vision 两路
    private static func recognizeOne(_ image: CGImage) async -> [[OCRWord]] {
        var passes = [await visionWords(image)]
        if let enhanced = contrastEnhanced(image) {
            passes.append(await visionWords(enhanced))
        }
        return passes
    }

    static func visionWords(_ image: CGImage) async -> [OCRWord] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = false
                request.customWords = ["纳斯达克", "QDII", "定投", "累计定投", "买入金额",
                                       "已投", "买入待确认", "总金额"] + OCRParser.companies
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(returning: [])
                    return
                }
                let observations = request.results ?? []
                var words: [OCRWord] = []
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    // Vision 按行给结果。行内按空白拆词，坐标优先用
                    // boundingBox(for:) 的真实子框——整行一个观察时按字符
                    // 占比猜横坐标会把金额猜到 minX 0.40 左边被过滤掉；
                    // 子框拿不到才退回字符占比估算
                    let box = obs.boundingBox   // 归一化，原点左下
                    let text = candidate.string
                    let conf = Double(candidate.confidence) * 100
                    var ranges: [Range<String.Index>] = []
                    var start: String.Index? = nil
                    for idx in text.indices {
                        if text[idx].isWhitespace {
                            if let s = start { ranges.append(s..<idx); start = nil }
                        } else if start == nil {
                            start = idx
                        }
                    }
                    if let s = start { ranges.append(s..<text.endIndex) }
                    if ranges.isEmpty {
                        words.append(OCRWord(text: text, confidence: conf,
                                             x0: box.minX, y0: 1 - box.maxY,
                                             x1: box.maxX, y1: 1 - box.minY))
                        continue
                    }
                    let totalChars = max(1, ranges.reduce(0) { $0 + text[$1].count })
                    var cursor = box.minX
                    for range in ranges {
                        let part = String(text[range])
                        var partBox = box
                        var real = false
                        do {
                            if let rect = try candidate.boundingBox(for: range) {
                                partBox = rect.boundingBox
                                real = true
                            }
                        } catch { real = false }
                        if real {
                            words.append(OCRWord(text: part, confidence: conf,
                                                 x0: partBox.minX, y0: 1 - partBox.maxY,
                                                 x1: partBox.maxX, y1: 1 - partBox.minY))
                        } else {
                            let w = box.width * Double(part.count) / Double(totalChars)
                            words.append(OCRWord(text: part, confidence: conf,
                                                 x0: cursor, y0: 1 - box.maxY,
                                                 x1: cursor + w, y1: 1 - box.minY))
                            cursor += w
                        }
                    }
                }
                continuation.resume(returning: words)
            }
        }
    }

    private static let ciContext = CIContext()
    private static func contrastEnhanced(_ image: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIColorControls") else { return nil }
        filter.setValue(ci, forKey: kCIInputImageKey)
        filter.setValue(0.0, forKey: kCIInputSaturationKey)
        filter.setValue(1.25, forKey: kCIInputContrastKey)
        filter.setValue(0.02, forKey: kCIInputBrightnessKey)
        guard let output = filter.outputImage else { return nil }
        return ciContext.createCGImage(output, from: ci.extent)
    }

    // MARK: - 收益符号颜色校验（红正绿负，矛盾则翻转标黄）
    private static func colorSignCheck(passes: inout [ParseResult], image: CGImage) {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        for pi in passes.indices {
            for code in passes[pi].holdings.keys {
                guard var profit = passes[pi].holdings[code]?.profit,
                      let b = profit.bbox, profit.value != 0 else { continue }
                let x0 = max(0, Int(b.x0 * Double(image.width)))
                let x1 = min(image.width, Int(b.x1 * Double(image.width)))
                // bbox 原点左上；CGContext 绘制后内存行序自上而下，直接用
                let y0 = max(0, Int(b.y0 * Double(image.height)))
                let y1 = min(image.height, Int(b.y1 * Double(image.height)))
                guard x1 - x0 >= 4, y1 - y0 >= 4 else { continue }
                var red = 0, green = 0
                for y in stride(from: y0, to: y1, by: 2) {
                    for x in stride(from: x0, to: x1, by: 2) {
                        let o = (y * image.width + x) * 4
                        let r = Int(pixels[o]), g = Int(pixels[o + 1]), bl = Int(pixels[o + 2])
                        if r > 120, r > g + 40, r > bl + 40 { red += 1 }
                        else if g > 90, g > r + 30, g > bl + 20 { green += 1 }
                    }
                }
                if profit.value > 0, green > red * 2, green > 20 {
                    profit.value = -profit.value
                    profit.flag = "warn"; profit.why = "符号按颜色（绿）修正，请核对"
                } else if profit.value < 0, red > green * 2, red > 20 {
                    profit.value = -profit.value
                    profit.flag = "warn"; profit.why = "符号按颜色（红）修正，请核对"
                }
                passes[pi].holdings[code]?.profit = profit
            }
        }
    }

    static func cgImage(from data: Data) -> CGImage? {
        UIImage(data: data)?.cgImage
    }
}
