import Foundation
import Vision
import AVFoundation
import CoreImage
import UIKit

/// 媒体识别：截图走 Vision 两路（原图 + 对比增强）投票；
/// 视频抽帧（约每 0.7 秒一帧、上限 48 帧）逐帧识别后按字段投票，
/// 滚动录屏里同一只基金会被多帧重复看到，投票天然去重纠错。
/// 收益符号再用像素颜色校验（红=正、绿=负），对齐网页版 colorSignCheck。
enum MediaOCR {

    struct Outcome {
        var holdings: ParseResult
        var plans: ParseResult
        var framesUsed: Int
    }

    /// 识别一组图片；kind 决定按持仓还是计划解析，both 时两类都解析（视频一镜到底）
    static func recognizeImages(_ images: [CGImage], kind: OCRKind?,
                                progress: @escaping (String) -> Void) async -> Outcome {
        var holdingPasses: [ParseResult] = []
        var planPasses: [ParseResult] = []
        for (i, image) in images.enumerated() {
            progress(images.count > 1 ? "识别第 \(i + 1)/\(images.count) 张…" : "识别中…")
            let passes = await recognizeOne(image)
            for words in passes {
                if kind == nil || kind == .holdings {
                    holdingPasses.append(OCRParser.parsePass(words: words, kind: .holdings))
                }
                if kind == nil || kind == .plans {
                    planPasses.append(OCRParser.parsePass(words: words, kind: .plans))
                }
            }
            if let first = images.first, kind != .plans {
                colorSignCheck(passes: &holdingPasses, image: first)
            }
        }
        return Outcome(
            holdings: OCRParser.merge(holdingPasses, kind: .holdings),
            plans: OCRParser.merge(planPasses, kind: .plans),
            framesUsed: images.count)
    }

    /// 视频抽帧识别：帧间隔按时长自适应，总帧数封顶防爆内存/耗时
    static func recognizeVideo(url: URL, kind: OCRKind?,
                               progress: @escaping (String) -> Void) async -> Outcome {
        progress("抽帧中…")
        let frames = await extractFrames(url: url)
        guard !frames.isEmpty else {
            return Outcome(holdings: ParseResult(), plans: ParseResult(), framesUsed: 0)
        }
        var holdingPasses: [ParseResult] = []
        var planPasses: [ParseResult] = []
        var seen = Set<String>()
        for (i, frame) in frames.enumerated() {
            progress("识别视频帧 \(i + 1)/\(frames.count)…")
            // 视频帧只跑原图一路，靠多帧投票；静止画面签名相同直接跳过
            let words = await visionWords(frame)
            let signature = words.map(\.text).joined(separator: "|")
            if seen.contains(signature) { continue }
            seen.insert(signature)
            if kind == nil || kind == .holdings {
                holdingPasses.append(OCRParser.parsePass(words: words, kind: .holdings))
            }
            if kind == nil || kind == .plans {
                planPasses.append(OCRParser.parsePass(words: words, kind: .plans))
            }
        }
        return Outcome(
            holdings: OCRParser.merge(holdingPasses, kind: .holdings),
            plans: OCRParser.merge(planPasses, kind: .plans),
            framesUsed: frames.count)
    }

    static func extractFrames(url: URL) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return [] }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return [] }
        let count = min(48, max(4, Int(seconds / 0.7)))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: 1206, height: 2622)
        var frames: [CGImage] = []
        for i in 0..<count {
            let t = seconds * (Double(i) + 0.5) / Double(count)
            let time = CMTime(seconds: t, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                frames.append(image)
            }
        }
        return frames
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
            let request = VNRecognizeTextRequest { req, _ in
                let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
                var words: [OCRWord] = []
                for obs in observations {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    // Vision 按行给结果，行内再按空格拆词并按字符占比切分横坐标，
                    // 让 lineNumbers 的右半区过滤（minX 0.40）继续成立
                    let box = obs.boundingBox   // 归一化，原点左下
                    let y0 = 1 - box.maxY, y1 = 1 - box.minY
                    let parts = candidate.string.split(separator: " ").map(String.init)
                    if parts.count <= 1 {
                        words.append(OCRWord(text: candidate.string,
                                             confidence: Double(candidate.confidence) * 100,
                                             x0: box.minX, y0: y0, x1: box.maxX, y1: y1))
                    } else {
                        let totalChars = max(1, parts.reduce(0) { $0 + $1.count })
                        var cursor = box.minX
                        for part in parts {
                            let w = box.width * Double(part.count) / Double(totalChars)
                            words.append(OCRWord(text: part,
                                                 confidence: Double(candidate.confidence) * 100,
                                                 x0: cursor, y0: y0, x1: cursor + w, y1: y1))
                            cursor += w
                        }
                    }
                }
                continuation.resume(returning: words)
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            request.customWords = ["纳斯达克", "QDII", "定投", "累计定投", "买入金额",
                                   "已投", "买入待确认", "总金额"] + OCRParser.companies
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                try? handler.perform([request])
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
