import SwiftUI
import UniformTypeIdentifiers

/// 设置：全部交互只在这里（校准/管理/备份/清空），主界面只查看。
struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var showImporter = false
    @State private var pendingImport: Data?
    @State private var importFailed = false
    @State private var clearStage = 0
    @State private var exportURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("截图校准") { ImportView(mode: .calibrate) }
                    NavigationLink("重新导入") { ImportView(mode: .full) }
                    NavigationLink("管理持仓") { ManageHoldingsView() }
                }
                Section("主题") {
                    Picker("涨跌颜色", selection: Binding(
                        get: { store.user.upDownIntl },
                        set: { store.user.upDownIntl = $0; store.saveUser() })) {
                        Text("红涨绿跌").tag(false)
                        Text("绿涨红跌").tag(true)
                    }
                    Text("预设 / 强调色 / 背景纹理（待实现）")
                        .foregroundStyle(.secondary)
                }
                Section {
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("导出备份", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button { showImporter = true } label: {
                        Label("恢复备份", systemImage: "square.and.arrow.down")
                    }
                }
                Section {
                    Button(role: .destructive) { clearStage = 1 } label: {
                        Text("清空数据")
                    }
                }
            }
            .navigationTitle("设置")
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { prepareExport() }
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
    @State private var removing: Holding?

    var body: some View {
        List {
            Section {
                ForEach(store.user.holdings) { h in
                    HStack {
                        Text(store.fund(h.code).name)
                        Spacer()
                        Text(Fmt.money(store.estAmount(h)))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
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
