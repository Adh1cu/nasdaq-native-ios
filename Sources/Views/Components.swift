import SwiftUI
import UIKit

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

// MARK: - 主题（色值逐项抄网页版 index.html 的 CSS 变量：系统浅/深 + a 高级黑 / b 暖米白 / c 冷灰蓝）
extension Color {
    init(rgb: UInt32, alpha: Double = 1) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255.0,
                  green: Double((rgb >> 8) & 0xFF) / 255.0,
                  blue: Double(rgb & 0xFF) / 255.0,
                  opacity: alpha)
    }
    init?(hexString: String) {
        guard let v = UserData.validHex(hexString),
              let n = UInt32(v.dropFirst(), radix: 16) else { return nil }
        self.init(rgb: n)
    }
    /// ColorPicker 选色回写用；取不到 RGB 分量时返回 nil（调用方保留旧值）
    var hexString: String? {
        var r: CGFloat = 0; var g: CGFloat = 0; var b: CGFloat = 0; var a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        func byte(_ v: CGFloat) -> Int { min(255, max(0, Int((v * 255).rounded()))) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
}

struct ThemeColors {
    var bg: Color; var card: Color; var text: Color; var muted: Color; var line: Color
    var accent: Color; var onAccent: Color; var accentBg: Color; var accentBorder: Color
    var red: Color; var green: Color; var amber: Color; var amberText: Color
    var redBg: Color; var greenBg: Color; var amberBg: Color
    var fill: Color; var glass: Color; var glass2: Color; var glassBorder: Color
    var shadow: Color; var hi: Color
    var isDark: Bool
    var serifDisplay: Bool   // 暖米白大数字用衬线（网页版 --display-font Songti SC）
    var texture: String      // "" 纯色 / mist 雾面渐变 / matte 哑光

    func displayFont(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        Font.system(size: size, weight: weight, design: serifDisplay ? .serif : .default)
    }

    /// 预设 + 自定义强调色叠加（对齐网页版 applyCustom：accent-bg 0.14、accent-brd 0.40、
    /// on-accent 按亮度 0.299R+0.587G+0.114B 大于 165 用 #141414 否则白）
    static func resolve(user: UserData, systemDark: Bool) -> ThemeColors {
        var t: ThemeColors
        switch user.themePreset {
        case "a": t = presetA
        case "b": t = presetB
        case "c": t = presetC
        default: t = systemDark ? systemDarkTheme : systemLight
        }
        t.texture = user.themeTexture
        if let hex = UserData.validHex(user.themeAccentHex),
           let n = UInt32(hex.dropFirst(), radix: 16) {
            let r = Double((n >> 16) & 0xFF), g = Double((n >> 8) & 0xFF), b = Double(n & 0xFF)
            t.accent = Color(rgb: n)
            t.accentBg = Color(rgb: n, alpha: 0.14)
            t.accentBorder = Color(rgb: n, alpha: 0.40)
            t.onAccent = (0.299 * r + 0.587 * g + 0.114 * b) > 165
                ? Color(rgb: 0x141414) : Color.white
        }
        return t
    }

    /// 设置页预设色块（底色 + 强调色环，对齐网页版 theme-opt 的 sw）
    static func presetSwatch(_ id: String) -> (bg: Color, accent: Color) {
        switch id {
        case "a": return (Color(rgb: 0x000000), Color(rgb: 0x7ABFA3))
        case "b": return (Color(rgb: 0xF5EFE3), Color(rgb: 0xC2402A))
        case "c": return (Color(rgb: 0xE7EDF4), Color(rgb: 0x2E5AA8))
        default: return (Color(rgb: 0xF2F2F7), Color(rgb: 0x007AFF))
        }
    }
    /// 强调色 7 色板（对齐网页版 accent-swatches）
    static let accentPalette: [String] = ["#007aff", "#2e7d9b", "#3a8a5c", "#c98a2d",
                                          "#c2402a", "#7a639e", "#b45a7d"]

    static let systemLight = ThemeColors(
        bg: Color(rgb: 0xF2F2F7), card: Color(rgb: 0xFFFFFF), text: Color(rgb: 0x000000),
        muted: Color(rgb: 0x3C3C43, alpha: 0.72), line: Color(rgb: 0x3C3C43, alpha: 0.12),
        accent: Color(rgb: 0x007AFF), onAccent: Color.white,
        accentBg: Color(rgb: 0x007AFF, alpha: 0.12), accentBorder: Color(rgb: 0x007AFF, alpha: 0.35),
        red: Color(rgb: 0xFF3B30), green: Color(rgb: 0x248A3D),
        amber: Color(rgb: 0xFF9500), amberText: Color(rgb: 0x9A5B00),
        redBg: Color(rgb: 0xFF3B30, alpha: 0.10), greenBg: Color(rgb: 0x34C759, alpha: 0.12),
        amberBg: Color(rgb: 0xFF9500, alpha: 0.14),
        fill: Color(rgb: 0x787880, alpha: 0.10), glass: Color(rgb: 0xFFFFFF, alpha: 0.72),
        glass2: Color(rgb: 0x787880, alpha: 0.08), glassBorder: Color(rgb: 0x3C3C43, alpha: 0.10),
        shadow: Color(rgb: 0x000000, alpha: 0.035), hi: Color(rgb: 0xFFFFFF, alpha: 0.60),
        isDark: false, serifDisplay: false, texture: "")

    static let systemDarkTheme = ThemeColors(
        bg: Color(rgb: 0x000000), card: Color(rgb: 0x1C1C1E), text: Color(rgb: 0xFFFFFF),
        muted: Color(rgb: 0xEBEBF5, alpha: 0.72), line: Color(rgb: 0x545458, alpha: 0.40),
        accent: Color(rgb: 0x84AEDE), onAccent: Color.white,
        accentBg: Color(rgb: 0x84AEDE, alpha: 0.16), accentBorder: Color(rgb: 0x84AEDE, alpha: 0.40),
        red: Color(rgb: 0xE5A29A), green: Color(rgb: 0x93C7A8),
        amber: Color(rgb: 0xD9B380), amberText: Color(rgb: 0xD9B380),
        redBg: Color(rgb: 0xE5A29A, alpha: 0.13), greenBg: Color(rgb: 0x93C7A8, alpha: 0.13),
        amberBg: Color(rgb: 0xD9B380, alpha: 0.13),
        fill: Color(rgb: 0x787880, alpha: 0.20), glass: Color(rgb: 0x1C1C1E, alpha: 0.72),
        glass2: Color(rgb: 0x787880, alpha: 0.16), glassBorder: Color(rgb: 0xFFFFFF, alpha: 0.12),
        shadow: Color(rgb: 0x000000, alpha: 0.25), hi: Color(rgb: 0xFFFFFF, alpha: 0.12),
        isDark: true, serifDisplay: false, texture: "")

    static let presetA = ThemeColors(
        bg: Color(rgb: 0x000000), card: Color(rgb: 0x141416), text: Color(rgb: 0xFFFFFF),
        muted: Color(rgb: 0xEBEBF5, alpha: 0.66), line: Color(rgb: 0xFFFFFF, alpha: 0.10),
        accent: Color(rgb: 0x7ABFA3), onAccent: Color(rgb: 0x0C2118),
        accentBg: Color(rgb: 0x7ABFA3, alpha: 0.15), accentBorder: Color(rgb: 0x7ABFA3, alpha: 0.40),
        red: Color(rgb: 0xE5A29A), green: Color(rgb: 0x9CC7A8),
        amber: Color(rgb: 0xD6B48A), amberText: Color(rgb: 0xD6B48A),
        redBg: Color(rgb: 0xE5A29A, alpha: 0.13), greenBg: Color(rgb: 0x9CC7A8, alpha: 0.13),
        amberBg: Color(rgb: 0xD6B48A, alpha: 0.13),
        fill: Color(rgb: 0xFFFFFF, alpha: 0.10), glass: Color(rgb: 0x141416, alpha: 0.72),
        glass2: Color(rgb: 0xFFFFFF, alpha: 0.07), glassBorder: Color(rgb: 0xFFFFFF, alpha: 0.13),
        shadow: Color(rgb: 0x000000, alpha: 0.45), hi: Color(rgb: 0xFFFFFF, alpha: 0.14),
        isDark: true, serifDisplay: false, texture: "")

    static let presetB = ThemeColors(
        bg: Color(rgb: 0xF5EFE3), card: Color(rgb: 0xFFFDF6), text: Color(rgb: 0x211C14),
        muted: Color(rgb: 0x564A3A, alpha: 0.78), line: Color(rgb: 0x786446, alpha: 0.16),
        accent: Color(rgb: 0xC2402A), onAccent: Color(rgb: 0xFFF8EE),
        accentBg: Color(rgb: 0xC2402A, alpha: 0.10), accentBorder: Color(rgb: 0xC2402A, alpha: 0.40),
        red: Color(rgb: 0xC62F1D), green: Color(rgb: 0x2E7D4F),
        amber: Color(rgb: 0xB97A1A), amberText: Color(rgb: 0x8A5A10),
        redBg: Color(rgb: 0xC62F1D, alpha: 0.09), greenBg: Color(rgb: 0x2E7D4F, alpha: 0.11),
        amberBg: Color(rgb: 0xB97A1A, alpha: 0.13),
        fill: Color(rgb: 0x8C7350, alpha: 0.12), glass: Color(rgb: 0xFFFAEE, alpha: 0.78),
        glass2: Color(rgb: 0x8C7350, alpha: 0.09), glassBorder: Color(rgb: 0x786446, alpha: 0.16),
        shadow: Color(rgb: 0x5A4628, alpha: 0.07), hi: Color(rgb: 0xFFFFFF, alpha: 0.75),
        isDark: false, serifDisplay: true, texture: "")

    static let presetC = ThemeColors(
        bg: Color(rgb: 0xE7EDF4), card: Color(rgb: 0xFFFFFF, alpha: 0.78), text: Color(rgb: 0x1D2C44),
        muted: Color(rgb: 0x344866, alpha: 0.76), line: Color(rgb: 0x465F82, alpha: 0.16),
        accent: Color(rgb: 0x2E5AA8), onAccent: Color.white,
        accentBg: Color(rgb: 0x2E5AA8, alpha: 0.12), accentBorder: Color(rgb: 0x2E5AA8, alpha: 0.38),
        red: Color(rgb: 0xD93A2B), green: Color(rgb: 0x1F8A4C),
        amber: Color(rgb: 0xE08A00), amberText: Color(rgb: 0x8A5A00),
        redBg: Color(rgb: 0xD93A2B, alpha: 0.10), greenBg: Color(rgb: 0x1F8A4C, alpha: 0.12),
        amberBg: Color(rgb: 0xE08A00, alpha: 0.14),
        fill: Color(rgb: 0x5A7396, alpha: 0.13), glass: Color(rgb: 0xF8FBFF, alpha: 0.66),
        glass2: Color(rgb: 0x5A7396, alpha: 0.10), glassBorder: Color(rgb: 0xFFFFFF, alpha: 0.65),
        shadow: Color(rgb: 0x283C5F, alpha: 0.09), hi: Color(rgb: 0xFFFFFF, alpha: 0.85),
        isDark: false, serifDisplay: false, texture: "")
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = ThemeColors.systemLight
}
extension EnvironmentValues {
    var theme: ThemeColors {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// 页面背景：主题底色 + 纹理（雾面=径向渐变光晕，哑光=细点阵+斜光，对齐网页版 data-texture）
struct ThemeBackground: View {
    var theme: ThemeColors
    var body: some View {
        ZStack {
            theme.bg
            if theme.texture == "mist" {
                RadialGradient(colors: [theme.accent.opacity(0.11), Color.clear],
                               center: UnitPoint(x: 0.12, y: -0.05),
                               startRadius: 0, endRadius: 480)
                RadialGradient(colors: [theme.text.opacity(0.06), Color.clear],
                               center: UnitPoint(x: 0.92, y: 0.04),
                               startRadius: 0, endRadius: 460)
                LinearGradient(colors: [theme.card.opacity(0.34), Color.clear],
                               startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.46))
            } else if theme.texture == "matte" {
                LinearGradient(colors: [theme.card.opacity(0.30), theme.text.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Canvas { ctx, size in
                    var path = Path()
                    var y: CGFloat = 3
                    while y < size.height {
                        var x: CGFloat = 3
                        while x < size.width {
                            path.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                            x += 6
                        }
                        y += 6
                    }
                    ctx.fill(path, with: .color(theme.text.opacity(0.07)))
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// 涨跌色：默认红涨绿跌，可在设置切绿涨红跌；色值随主题（深色柔和色，不用高饱和）。
struct Palette {
    let theme: ThemeColors
    let intl: Bool
    var up: Color { intl ? theme.green : theme.red }
    var down: Color { intl ? theme.red : theme.green }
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
        var cols = theme.isDark ? Self.donutDark : Self.donutLight
        if !intl { cols.swapAt(4, 7) }   // 红涨绿跌时红/绿位置互换，对齐网页版
        return cols
    }
}

extension View {
    func palette(_ store: AppStore, _ theme: ThemeColors) -> Palette {
        Palette(theme: theme, intl: store.user.upDownIntl)
    }
}

/// 液态玻璃卡片：iOS 26+ 用系统 glassEffect 真玻璃（主题色 tint，保住预设观感），
/// 旧系统退回主题 card 色 + 高光渐变兜底。圆角 30、内边距 24x22 对齐网页版 .card。
/// 编译须 iOS 26 SDK（workflow macos-26 / Xcode 26），运行旧系统走兜底分支。
struct GlassCard<Content: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder var content: Content
    var body: some View {
        let base = content
            .padding(.horizontal, 22).padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        if #available(iOS 26.0, *) {
            base.glassEffect(
                .regular.tint(theme.card.opacity(theme.isDark ? 0.45 : 0.60)),
                in: RoundedRectangle(cornerRadius: 30))
        } else {
            base
                .background(theme.card, in: RoundedRectangle(cornerRadius: 30))
                .overlay {
                    RoundedRectangle(cornerRadius: 30)
                        .fill(LinearGradient(colors: [theme.hi.opacity(0.45), Color.clear],
                                             startPoint: .top,
                                             endPoint: UnitPoint(x: 0.5, y: 0.28)))
                        .allowsHitTesting(false)
                }
                .overlay(RoundedRectangle(cornerRadius: 30)
                    .strokeBorder(theme.glassBorder, lineWidth: 1))
                .shadow(color: theme.shadow, radius: 16, x: 0, y: 6)
                .shadow(color: theme.shadow, radius: 2, x: 0, y: 1)
        }
    }
}

/// 四页右上角统一设置齿轮（用户 2026-12-24 定：设置不能只有主页能开）
struct SettingsGearButton: View {
    @State private var showSettings = false
    var body: some View {
        Button { showSettings = true } label: { Image(systemName: "gearshape") }
            .accessibilityLabel("设置")
            .sheet(isPresented: $showSettings) { SettingsView() }
    }
}

/// 主按钮：accent 底 + on-accent 字（对齐网页版 button），浅色强调色下文字不发白
struct AccentButtonStyle: ButtonStyle {
    var theme: ThemeColors
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(theme.onAccent)
            .padding(.horizontal, 22).padding(.vertical, 11)
            .background(theme.accent, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct Tag: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// 卡片内分隔线（主题 line 色）
struct ThemeDivider: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Rectangle().fill(theme.line).frame(height: 1)
    }
}

struct PageScroll<Content: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .scrollIndicators(.hidden)
        .background { ThemeBackground(theme: theme) }
        .foregroundStyle(theme.text)
        .tint(theme.accent)
    }
}
