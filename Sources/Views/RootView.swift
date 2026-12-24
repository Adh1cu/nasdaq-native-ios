import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // 主题在根部解析后经 environment 下发四页；这里读到的 scheme 是系统深浅
        // （preferredColorScheme 只作用于 TabView 子树），system 预设据此跟随。
        // 预设 a 强制深色、b/c 强制浅色，system 不强制。
        let theme = ThemeColors.resolve(user: store.user, systemDark: scheme == .dark)
        // 原生 TabView：iOS 26+ 系统自动液态玻璃 Tab Bar；旧系统为标准毛玻璃。
        TabView {
            // 底栏图标照搬网页版 tabbar SVG：房子 / 四根柱 / 钞票（圆角矩形+圆心）/ 上升折线箭头
            HomeView().tabItem { Label("主页", systemImage: "house") }
            HoldingsView().tabItem { Label("持仓", systemImage: "chart.bar") }
            InvestView().tabItem { Label("投入", systemImage: "banknote") }
            MarketView().tabItem { Label("市场", systemImage: "chart.line.uptrend.xyaxis") }
        }
        .tint(theme.accent)
        .environment(\.theme, theme)
        .preferredColorScheme(forcedScheme)
        .onChange(of: scenePhase) { _, phase in
            // 进后台时排下一次限额检查
            if phase == .background, store.user.limitAlertsEnabled {
                LimitAlert.scheduleNext()
            }
        }
    }

    private var forcedScheme: ColorScheme? {
        switch store.user.themePreset {
        case "a": return .dark
        case "b", "c": return .light
        default: return nil
        }
    }
}
