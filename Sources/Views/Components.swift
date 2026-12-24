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
        if intl { return dark ? Color(red: .58, green: .78, blue: .66) : Color(red: .14, green: .54, blue: .24) }
        return dark ? Color(red: .90, green: .64, blue: .60) : Color(red: 1, green: .23, blue: .19)
    }
    var down: Color {
        if intl { return dark ? Color(red: .90, green: .64, blue: .60) : Color(red: 1, green: .23, blue: .19) }
        return dark ? Color(red: .58, green: .78, blue: .66) : Color(red: .14, green: .54, blue: .24)
    }
    func trend(_ v: Double) -> Color { v >= 0 ? up : down }
    static let donutLight: [Color] = [
        Color(red: 0, green: .48, blue: 1), Color(red: .37, green: .36, blue: .90),
        Color(red: .39, green: .82, blue: 1), Color(red: .19, green: .69, blue: .78),
        Color(red: .20, green: .78, blue: .35), Color(red: 1, green: .62, blue: .04),
        Color(red: .75, green: .35, blue: .95), Color(red: 1, green: .39, blue: .51),
        Color(red: .56, green: .56, blue: .58), Color(red: .67, green: .55, blue: .41),
    ]
    static let donutDark: [Color] = [
        Color(red: .52, green: .68, blue: .87), Color(red: .60, green: .59, blue: .85),
        Color(red: .58, green: .77, blue: .85), Color(red: .52, green: .75, blue: .77),
        Color(red: .56, green: .78, blue: .66), Color(red: .85, green: .70, blue: .50),
        Color(red: .75, green: .64, blue: .84), Color(red: .87, green: .63, blue: .68),
        Color(red: .66, green: .66, blue: .68), Color(red: .76, green: .67, blue: .56),
    ]
    func donutColors() -> [Color] {
        var cols = dark ? donutDark : donutLight
        if !intl { cols.swapAt(4, 7) }   // 红涨绿跌时红/绿位置互换，对齐网页版
        return cols
    }
}

extension View {
    func palette(_ store: AppStore, _ scheme: ColorScheme) -> Palette {
        Palette(intl: store.user.upDownIntl, dark: scheme == .dark)
    }
}

/// 玻璃卡片：iOS 26 用真 glassEffect，旧系统退回 material
struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(iOS 26.0, *) {
            content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
        } else {
            content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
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
