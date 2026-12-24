import Foundation
import ActivityKit

/// 灵动岛导入引导：进导入页自动挂上，切到支付宝录屏时岛上显示该滑什么；
/// 识别中/确认/完成随步骤更新，离开导入页结束。系统关了实时活动就静默跳过。
@MainActor
final class ImportGuide {
    static let shared = ImportGuide()
    private var activity: Activity<ImportGuideAttributes>?

    var isEnabledBySystem: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func start(modeName: String, title: String, instruction: String, progress: Double) {
        guard isEnabledBySystem else { return }
        if activity != nil {
            update(title: title, instruction: instruction, progress: progress)
            return
        }
        let attributes = ImportGuideAttributes(modeName: modeName)
        let state = ImportGuideAttributes.ContentState(
            title: title, instruction: instruction, progress: progress)
        activity = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil)
    }

    func update(title: String, instruction: String, progress: Double) {
        guard let activity else { return }
        let state = ImportGuideAttributes.ContentState(
            title: title, instruction: instruction, progress: progress)
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
