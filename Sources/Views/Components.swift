import SwiftUI

// MARK: - 格式化（对齐网页版 fmt/money/dailyMoney/smoney；不显示基金代码）
enum Fmt {
    static func num(_ n: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2; f.maximumFractionDigits = 2
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: NSNumber(value: n)) ?? String(format: "%.2f", n)
    }
    static func money(_ n: Double) -> String { (n < 0 ? "-¥" : "¥") + num(abs(n)) }
    static func smoney(_ n: Double) -> String { (n > 0 ? "+¥" : n < 0 ? "-¥" : "¥") + num(abs(n)) }
    static func daily(_ n: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal; f.maximumFractionDigits = 2
        f.locale = Locale(identifier: "zh_CN")
        return "¥" + (f.string(from: NSNumber(value: n)) ?? "\(n)")
    }
}

/// 涨跌色：默认红涨绿跌，可在设置切绿涨红跌。深色用柔和色，不用高饱和。
struct Palette {
    let intl: Bool
    let dark: Bool
    var up: Color {
        if intl { return dark ? Color(red: 0.58, green: 0.78, blue: 0.66) : Color(red: 0.14, green: 0.54, blue: 0.24) }
        return dark ? Color(red: 0.90, green: 0.64, blue: 0.60) : Color(red: 1, green: 0.23, blue: 0.19)
    }
    var down: Color {
        if intl { return dark ? Color(red: 0.90, green: 0.64, blue: 0.60) : Color(red: 1, green: 0.23, blue: 0.19) }
        return dark ? Color(red: 0.58, green: 0.78, blue: 0.66) : Color(red: 0.14, green: 0.54, blue: 0.24)
    }
    func trend(_ v: Double) -> Color { v >= 0 ? up : down }
    static let donutLight: [Color] = [
        Color(red: 0, green: 0.48, blue: 1), Color(red: 0.37, green: 0.36, blue: 0.90),
        Color(red: 0.39, green: 0.82, blue: 1), Color(red: 0.19, green: 0.69, blue: 0.78),
        Color(red: 0.20, green: 0.78, blue: 0.35), Color(red: 1, green: 0.62, blue: 0.04),
        Color(red: 0.75, green: 0.35, blue: 0.95), Color(red: 1, green: 0.39, blue: 0.51),
        Color(red: 0.56, green: 0.56, blue: 0.58), Color(red: 0.67, green: 0.55, blue: 0.41),
    ]
    static let donutDark: [Color] = [
        Color(red: 0.52, green: 0.68, blue: 0.87), Color(red: 0.60, green: 0.59, blue: 0.85),
        Color(red: 0.58, green: 0.77, blue: 0.85), Color(red: 0.52, green: 0.75, blue: 0.77),
        Color(red: 0.56, green: 0.78, blue: 0.66), Color(red: 0.85, green: 0.70, blue: 0.50),
        Color(red: 0.75, green: 0.64, blue: 0.84), Color(red: 0.87, green: 0.63, blue: 0.68),
        Color(red: 0.66, green: 0.66, blue: 0.68), Color(red: 0.76, green: 0.67, blue: 0.56),
    ]
    func donutColors() -> [Color] {
        var cols = dark ? Self.donutDark : Self.donutLight
        if !intl { cols.swapAt(4, 7) }   // 红涨绿跌时红/绿位置互换，对齐网页版
        return cols
    }
}

extension View {
    func palette(_ store: AppStore, _ scheme: ColorScheme) -> Palette {
        Palette(intl: store.user.upDownIntl, dark: scheme == .dark)
    }
}

/// 玻璃卡片：material 兜底（当前 SDK 无 glassEffect 符号，#available 也救不了编译；
/// 原生 TabView 在 iOS 26+ 仍自动液态玻璃。等 runner 升到含 glassEffect 的 SDK 再换回）
struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
    }
}

struct Tag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }
}

struct PageScroll<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
    }
}
