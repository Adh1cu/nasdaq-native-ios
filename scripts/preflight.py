#!/usr/bin/env python3
import json, pathlib, plistlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
errs = []
def chk(cond, msg):
    if not cond: errs.append(msg)
for p in ["project.yml","Info.plist","Assets.xcassets/AppIcon.appiconset/icon-1024.png",
          "Resources/limits.json","Sources/App/NasdaqDCAApp.swift"]:
    chk((root/p).exists(), f"缺 {p}")
info = plistlib.loads((root/"Info.plist").read_bytes())
chk(info.get("MinimumOSVersion")=="17.0", "MinimumOSVersion 非 17.0")
chk("NSAppTransportSecurity" not in info, "原生版不应有 ATS 本机放行")
icon = json.loads((root/"Assets.xcassets/AppIcon.appiconset/Contents.json").read_text())
chk(any(i.get("idiom")=="universal" for i in icon["images"]), "图标非单尺寸 universal")
limits = json.loads((root/"Resources/limits.json").read_text())
chk(len(limits.get("funds",{}))>=30, "limits.json funds 不足")
src = "".join(p.read_text() for p in root.glob("Sources/**/*.swift"))
chk("import WebKit" not in src, "原生版混入 WebKit")
chk("@main" in src, "缺 @main")
for sym in ["SectorMark","FearGreedGauge","backupFunds","importBackup","recordSnapshot",
            "alipayCap","红涨绿跌","已暂停的计划也要截"]:
    chk(sym in src, f"缺关键实现 {sym}")
chk(src.count('code: "')>=33, "基金池不足 33 只")
chk("127.0.0.1" not in src and "URLRequest" not in src, "原生版混入套壳残留")
import re
chk(not re.search(r'(?<![0-9A-Za-z_.%")])\.\d', src), "裸浮点字面量 .50 类（须写 0.50）")
chk(".glassEffect(" in src and "#available(iOS 26" in src, "GlassCard 须 iOS 26 glassEffect 真玻璃+旧系统兜底")
chk("Self.donutDark" in src and "Self.donutLight" in src, "donut 色板须 Self. 前缀引用")
for sym in ["VNRecognizeTextRequest","AVAssetImageGenerator","OCRParser","matchFundLine",
            "themePreset","themeAccentHex","themeTexture","ParticleSphere","已暂停的计划也要截"]:
    chk(sym in src, f"第二阶段缺 {sym}")
chk("待实现" not in src, "仍有待实现占位")
# 第三阶段：限额推送 + 小组件 + 灵动岛
for pth in ["App.entitlements","Widget.entitlements","WidgetInfo.plist",
            "WidgetSources/NasdaqWidgets.swift","Sources/Shared/SharedModels.swift",
            "Sources/Services/LimitAlert.swift","Sources/Services/ImportGuide.swift"]:
    chk((root/pth).exists(), f"缺 {pth}")
chk(info.get("BGTaskSchedulerPermittedIdentifiers")==["com.adh1cu.nasdaq-dca.limit-refresh"],
    "Info.plist 后台任务标识不对")
chk(info.get("NSSupportsLiveActivities") is True, "Info.plist 缺灵动岛声明")
chk("fetch" in info.get("UIBackgroundModes",[]), "Info.plist 缺后台 fetch")
widget_src = (root/"WidgetSources/NasdaqWidgets.swift").read_text()
for sym in ["WidgetBundle","ActivityConfiguration","StaticConfiguration","accessoryRectangular"]:
    chk(sym in widget_src, f"小组件缺 {sym}")
for sym in ["BGAppRefreshTaskRequest","UNUserNotificationCenter","checkLimitChanges",
            "limitAlertsEnabled","importGuideEnabled","Activity.request",
            "reloadAllTimelines","backgroundTask(.appRefresh"]:
    chk(sym in src, f"第三阶段缺 {sym}")
proj = (root/"project.yml").read_text()
chk("NasdaqDCAWidgets" in proj and "app-extension" in proj, "project.yml 缺小组件 target")

# 第四阶段：导入数据流程 / 四页齿轮 / 新 SDK / 恐贪详情
wf = (root/".github/workflows/build-ios.yml").read_text()
chk("macos-26" in wf and "Xcode_26" in wf, "workflow 须 macos-26 + Xcode 26（iOS 26 SDK 真玻璃）")
for sym in ["导入数据", "视频导入", "持仓视频", "计划视频", "补截持仓", "补截计划",
            "SettingsGearButton", "FearGreedDetailView", "历史走势"]:
    chk(sym in src, f"第四阶段缺 {sym}")
chk(src.count("SettingsGearButton()") >= 4, "四页右上角都须有设置齿轮")
chk("截图导入" not in (root/"Sources/Views/HomeView.swift").read_text(),
    "主页入口须叫导入数据，不能再写截图导入")
fg = limits.get("fear_greed") or {}
chk(len(fg.get("history", [])) >= 100, "包内 limits.json 恐贪历史不足")
chk(len(fg.get("components", [])) == 7, "包内 limits.json 恐贪分项须 7 个")
# 测试通知：设置按钮 + 3 秒系统排程（划掉后台也能收到）
for sym in ["发送测试通知", "scheduleTestNotification",
            "UNTimeIntervalNotificationTrigger(timeInterval: 3"]:
    chk(sym in src, f"测试通知缺 {sym}")
# 视频长图拼接管线：密集抽帧探针 + 关键帧选择 + Vision 配准拼接 + 长图切片
for sym in ["VNTranslationalImageRegistrationRequest", "selectKeyframes",
            "stitchLongImage", "sliceLongImage", "laplacianVariance",
            "extractProbes"]:
    chk(sym in src, f"视频拼接管线缺 {sym}")
chk("seconds / 0.7" not in src, "视频抽帧仍是旧 0.7 秒稀疏间隔")
if errs:
    print("PREFLIGHT FAIL"); [print("-",e) for e in errs]; sys.exit(1)
print("preflight ok")
