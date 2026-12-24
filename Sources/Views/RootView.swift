import SwiftUI

struct RootView: View {
    var body: some View {
        // 原生 TabView：iOS 26+ 系统自动液态玻璃 Tab Bar；旧系统为标准毛玻璃。
        // 背景全程系统色，深色模式无白边（无 WKWebView、无 overscroll 露白）。
        TabView {
            HomeView().tabItem { Label("主页", systemImage: "house") }
            HoldingsView().tabItem { Label("持仓", systemImage: "chart.pie") }
            InvestView().tabItem { Label("投入", systemImage: "calendar.badge.clock") }
            MarketView().tabItem { Label("市场", systemImage: "newspaper") }
        }
    }
}
