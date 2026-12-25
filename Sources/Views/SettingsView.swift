import SwiftUI
import UniformTypeIdentifiers

private struct PresetOption: Identifiable {
    let id: String
    let name: String
}

/// 设置：全部交互只在这里（校准/管理/备份/清空），主界面只查看。
struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var showImporter = false
    @State private var pendingImport: Data?
    @State private var importFailed = false
    @State private var clearStage = 0
    @State private var exportURL: URL?
    @State private var notifDenied = false

    private let presets: [PresetOption] = [
        PresetOption(id: "system", name: "系统"),
        PresetOption(id: "a", name: "高级黑"),
        PresetOption(id: "b", name: "暖米白"),
        PresetOption(id: "c", name: "冷灰蓝"),
    ]

    var body: some View {
        // 设置页是 sheet，自己解析并注入主题，保证选主题时本页立刻跟着变
        let theme = ThemeColors.resolve(user: store.user, systemDark: scheme == .dark)
        NavigationStack {
            List {
                Section {
                    NavigationLink("校准持仓") { ImportView(mode: .calibrate) }
                        .listRowBackground(theme.card)
                    NavigationLink("重新导入数据") { ImportView(mode: .full) }
                        .listRowBackground(theme.card)
                    NavigationLink("管理持仓") { ManageHoldingsView() }
                        .listRowBackground(theme.card)
                }
                Section("提醒") {
                    Toggle("限额变化提醒", isOn: Binding(
                        get: { store.user.limitAlertsEnabled },
                        set: { on in
                            store.user.limitAlertsEnabled = on
                            store.saveUser()
                            if on {
                                Task {
                                    await LimitAlert.requestAuthorizationIfNeeded()
                                    notifDenied = await LimitAlert.authorizationStatus() == .denied
                                }
                                LimitAlert.scheduleNext()
                            } else {
                                LimitAlert.cancel()
                            }
                        }))
                        .listRowBackground(theme.card)
                    if store.user.limitAlertsEnabled {
                        Text(notifDenied
                             ? "系统通知没开，去 iPhone 设置里给纳指管家打开通知。"
                             : "持仓基金限额变了发通知，后台在数据更新后查（系统调度，可能延迟）。")
                            .font(.caption)
                            .foregroundStyle(notifDenied ? theme.red : theme.muted)
                            .listRowBackground(theme.card)
                    }
                    Toggle("每日涨跌提醒", isOn: Binding(
                        get: { store.user.dailyProfitAlertsEnabled },
                        set: { on in
                            store.user.dailyProfitAlertsEnabled = on
                            store.saveUser()
                            if on {
                                Task {
                                    await LimitAlert.requestAuthorizationIfNeeded()
                                    notifDenied = await LimitAlert.authorizationStatus() == .denied
                                }
                                LimitAlert.scheduleNext()
                                store.refreshDailyProfitNotification()
                            } else {
                                DailyProfitAlert.cancelAll()
                            }
                        }))
                        .listRowBackground(theme.card)
                    if store.user.dailyProfitAlertsEnabled {
                        Toggle("通知隐藏金额", isOn: Binding(
                            get: { store.user.dailyProfitHideAmount },
                            set: { store.user.dailyProfitHideAmount = $0; store.saveUser() }))
                            .listRowBackground(theme.card)
                        Text("每晚约 21:40 发今日涨跌+总金额，标清净值日期和覆盖只数"
                             + "（QDII 净值滞后）；同一批净值只发一次，数据过期不发旧数。"
                             + "本地通知，持仓不出手机；系统调度可能延迟。")
                            .font(.caption).foregroundStyle(theme.muted)
                            .listRowBackground(theme.card)
                    }
                    Toggle("灵动岛导入引导", isOn: Binding(
                        get: { store.user.importGuideEnabled },
                        set: { store.user.importGuideEnabled = $0; store.saveUser() }))
                        .listRowBackground(theme.card)
                    Text("导入时切到支付宝录屏，灵动岛上显示该滑什么。")
                        .font(.caption).foregroundStyle(theme.muted)
                        .listRowBackground(theme.card)
                }

                Section("市场页展示主题") {
                    ForEach(store.availableThemes) { t in
                        Toggle(t.name, isOn: Binding(
                            get: { store.effectiveMarketThemes.contains(t.id) },
                            set: { on in
                                var chosen = Set(store.effectiveMarketThemes)
                                if on { chosen.insert(t.id) } else { chosen.remove(t.id) }
                                store.user.marketThemes =
                                    MarketThemes.all.map(\.id).filter { chosen.contains($0) }
                                store.saveUser()
                            }))
                            .listRowBackground(theme.card)
                    }
                    Button("恢复自动（纳指+持仓主题）") {
                        store.user.marketThemes = nil
                        store.saveUser()
                    }
                    .listRowBackground(theme.card)
                    Text(store.user.marketThemes == nil
                         ? "当前自动：默认纳指100，持仓有的主题自动加上。"
                         : "当前手动勾选，不再随持仓自动加。")
                        .font(.caption).foregroundStyle(theme.muted)
                        .listRowBackground(theme.card)
                }
                Section("主题") {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(presets) { p in presetButton(p, theme) }
                    }
                    .padding(.vertical, 4)
                    .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                    .listRowBackground(theme.card)
                    accentRow(theme)
                        .listRowBackground(theme.card)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("底色纹理")
                        Picker("底色纹理", selection: Binding(
                            get: { store.user.themeTexture },
                            set: { store.user.themeTexture = $0; store.saveUser() })) {
                            Text("纯色").tag("")
                            Text("雾面渐变").tag("mist")
                            Text("哑光").tag("matte")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(theme.card)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("涨跌颜色")
                        Picker("涨跌颜色", selection: Binding(
                            get: { store.user.upDownIntl },
                            set: { store.user.upDownIntl = $0; store.saveUser() })) {
                            Text("红涨绿跌").tag(false)
                            Text("绿涨红跌").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(theme.card)
                    Text("点预设会清掉自选强调色和底色纹理；涨跌颜色不受影响。")
                        .font(.caption).foregroundStyle(theme.muted)
                        .listRowBackground(theme.card)
                }
                Section {
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("导出备份", systemImage: "square.and.arrow.up")
                                .foregroundStyle(theme.text)
                        }
                        .listRowBackground(theme.card)
                    }
                    Button { showImporter = true } label: {
                        Label("恢复备份", systemImage: "square.and.arrow.down")
                            .foregroundStyle(theme.text)
                    }
                    .listRowBackground(theme.card)
                }
                Section {
                    Button(role: .destructive) { clearStage = 1 } label: {
                        Text("清空数据").foregroundStyle(theme.red)
                    }
                    .listRowBackground(theme.card)
                }
            }
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            .background { ThemeBackground(theme: theme) }
            .foregroundStyle(theme.text)
            .navigationTitle("设置")
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { prepareExport(); Task { notifDenied = await LimitAlert.authorizationStatus() == .denied } }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result,
                      url.startAccessingSecurityScopedResource() else { return }
                defer { url.stopAccessingSecurityScopedResource() }
                if let data = try? Data(contentsOf: url) {
                    pendingImport = data
                } else {
                    importFailed = true
                }
            }
            .confirmationDialog("恢复备份？", isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }),
                titleVisibility: .visible) {
                Button("覆盖恢复", role: .destructive) {
                    if let data = pendingImport, !store.importBackup(data) {
                        importFailed = true
                    }
                    pendingImport = nil
                    prepareExport()
                }
                Button("取消", role: .cancel) { pendingImport = nil }
            } message: {
                Text("用备份覆盖本机数据？现在的持仓会被换掉。")
            }
            .alert("备份文件读不了，换一个试试", isPresented: $importFailed) {
                Button("好", role: .cancel) {}
            }
            .confirmationDialog("清空数据？", isPresented: Binding(
                get: { clearStage == 1 },
                set: { if !$0 && clearStage == 1 { clearStage = 0 } }),
                titleVisibility: .visible) {
                Button("清空", role: .destructive) { clearStage = 2 }
                Button("取消", role: .cancel) { clearStage = 0 }
            } message: {
                Text("清空本机全部持仓与设置？")
            }
            .confirmationDialog("真的清空？", isPresented: Binding(
                get: { clearStage == 2 },
                set: { if !$0 && clearStage == 2 { clearStage = 0 } }),
                titleVisibility: .visible) {
                Button("真的清空", role: .destructive) {
                    store.clearAll(); clearStage = 0; prepareExport()
                }
                Button("取消", role: .cancel) { clearStage = 0 }
            } message: {
                Text("没导出的备份找不回来。")
            }
        }
        .tint(theme.accent)
        .environment(\.theme, theme)
        .preferredColorScheme(forcedScheme)
    }

    private var forcedScheme: ColorScheme? {
        switch store.user.themePreset {
        case "a": return .dark
        case "b", "c": return .light
        default: return nil
        }
    }

    /// 预设色块（对齐网页版 theme-opt：色圆 + 名 + 勾，选中 accent 描边 + accent-bg 底）。
    /// 点预设清自定义强调色与纹理，涨跌颜色不清。
    private func presetButton(_ p: PresetOption, _ theme: ThemeColors) -> some View {
        let on = store.user.themePreset == p.id
        let sw = ThemeColors.presetSwatch(p.id)
        return Button {
            store.user.themePreset = p.id
            store.user.themeAccentHex = nil
            store.user.themeTexture = ""
            store.saveUser()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    if p.id == "system" {
                        Circle().fill(LinearGradient(
                            stops: [Gradient.Stop(color: Color(rgb: 0xF2F2F7), location: 0),
                                    Gradient.Stop(color: Color(rgb: 0xF2F2F7), location: 0.5),
                                    Gradient.Stop(color: Color(rgb: 0x1C1C1E), location: 0.5),
                                    Gradient.Stop(color: Color(rgb: 0x1C1C1E), location: 1)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                    } else {
                        Circle().fill(sw.bg)
                        Circle().strokeBorder(sw.accent, lineWidth: 3).padding(4)
                    }
                }
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(theme.glassBorder, lineWidth: 0.5))
                Text(p.name).font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.text)
                Spacer()
                if on {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(on ? theme.accentBg : theme.glass2,
                        in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .strokeBorder(on ? theme.accent : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    /// 强调色：7 色板圆点 + ColorPicker 自选（对齐网页版 accent-swatches）
    private func accentRow(_ theme: ThemeColors) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("强调色")
            HStack(spacing: 8) {
                ForEach(ThemeColors.accentPalette, id: \.self) { hex in
                    Button {
                        store.user.themeAccentHex = hex
                        store.saveUser()
                    } label: {
                        Circle().fill(Color(hexString: hex) ?? theme.accent)
                            .frame(width: 28, height: 28)
                            .overlay {
                                if store.user.themeAccentHex == hex {
                                    Circle().strokeBorder(theme.text, lineWidth: 2)
                                        .frame(width: 36, height: 36)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("强调色 \(hex)")
                }
                ColorPicker("自选颜色", selection: Binding(
                    get: { Color(hexString: store.user.themeAccentHex ?? "") ?? theme.accent },
                    set: { picked in
                        if let hex = picked.hexString, hex != store.user.themeAccentHex {
                            store.user.themeAccentHex = hex
                            store.saveUser()
                        }
                    }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 32, height: 32)
                Text("自选").font(.caption).foregroundStyle(theme.muted)
            }
        }
        .padding(.vertical, 4)
    }

    private func prepareExport() {
        guard let data = store.exportBackupData() else { exportURL = nil; return }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"; fmt.locale = Locale(identifier: "en_US_POSIX")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nasdaq-dca-backup-\(fmt.string(from: Date())).json")
        try? data.write(to: url)
        exportURL = url
    }
}

/// 管理持仓：二级页，左滑移出 + 二次确认
struct ManageHoldingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var removing: Holding?

    var body: some View {
        List {
            Section {
                ForEach(store.user.holdings) { h in
                    HStack {
                        Text(store.fund(h.code).name)
                        Spacer()
                        Text(Fmt.money(store.estAmount(h)))
                            .foregroundStyle(theme.muted).monospacedDigit()
                    }
                    .listRowBackground(theme.card)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { removing = h } label: {
                            Label("移出", systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text("左滑移出")
            }
        }
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .background { ThemeBackground(theme: theme) }
        .foregroundStyle(theme.text)
        .navigationTitle("管理持仓")
        .confirmationDialog("移出这只？", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }),
            titleVisibility: .visible) {
            Button("移出", role: .destructive) {
                if let h = removing { store.removeHolding(code: h.code) }
                removing = nil
            }
            Button("取消", role: .cancel) { removing = nil }
        } message: {
            Text(removing.map { store.fund($0.code).name } ?? "")
        }
    }
}
