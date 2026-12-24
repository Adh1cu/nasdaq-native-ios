import SwiftUI
import PhotosUI

enum ImportMode { case full, calibrate }

/// 截图导入：Vision 原生 OCR（VNRecognizeTextRequest, zh-Hans）替代网页版 Tesseract.js。
/// 解析规则从 public/index.html 的 parsePass/matchFundLine 等移植，是全项目最费劲一块。
struct ImportView: View {
    var mode: ImportMode
    @State private var items: [PhotosPickerItem] = []
    var body: some View {
        VStack(spacing: 16) {
            Text(mode == .full ? "截持仓 → 截计划 → 看结果" : "截持仓校准")
                .font(.headline)
            if mode == .full {
                Label("已暂停的计划也要截", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.headline)
            }
            PhotosPicker(selection: $items, matching: .images) {
                Label("选择截图", systemImage: "photo.on.rectangle")
            }
            Text("OCR 与解析待实现，见 PLAN.md").foregroundStyle(.secondary)
        }
        .padding()
        .navigationTitle("截图导入")
    }
}
