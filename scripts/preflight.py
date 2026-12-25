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
# 测试通知是临时入口，测完已删，不许残留
for sym in ["发送测试通知", "scheduleTestNotification", "testNote"]:
    chk(sym not in src, f"测试通知入口须已删除，残留 {sym}")
# 市场页横滑须方向判定（竖滑拇指弧线左漂误触切新闻）
chk("abs(w) > 60" in src and "abs(w) > abs(h) * 2" in src,
    "市场页横滑缺方向判定 abs(width)>60 且 >abs(height)*2")
# 滚动条全隐藏：PageScroll（四页/导入/恐贪详情）+ 设置/管理持仓两个 List
# 逐文件查：仓库文件版本不一致时能直接看出缺哪个文件（曾因 Components.swift 未同步计数 2<3）
for _f, _n in [("Sources/Views/Components.swift", 1), ("Sources/Views/SettingsView.swift", 2)]:
    _c = (root/_f).read_text().count(".scrollIndicators(.hidden)")
    chk(_c >= _n, f"滚动条须全隐藏：{_f} 应有 {_n} 处 scrollIndicators(.hidden)，实际 {_c} 处")
chk(".scrollIndicators(.visible" not in src and ".scrollIndicators(.automatic" not in src,
    "不许显式显示滚动条")
# 视频长图拼接管线：密集抽帧探针 + 关键帧选择 + Vision 配准分段拼接 + 长图切片
# 先拼长图后识别为主路，认不全才补认关键帧；尾部控制中心帧须丢弃
for sym in ["VNTranslationalImageRegistrationRequest", "selectKeyframes",
            "stitchSegments", "sliceLongImage", "laplacianVariance",
            "extractProbes", "dropTailScene", "补认关键帧",
            # 鲁棒性分级兜底: 硬不全/无锚点分开, 计划计数锚点, 增强/加密/错位/放大路
            "incomplete", "unanchored", "expectedPlans", "进行中",
            "增强补认", "加密补认", "错位补认", "放大补认"]:
    chk(sym in src, f"视频拼接管线缺 {sym}")
chk("stitchLongImage" not in src, "旧单段拼接 stitchLongImage 须已移除")
chk("seconds / 0.7" not in src, "视频抽帧仍是旧 0.7 秒稀疏间隔")
# 折行基金名：全角归一化 + 折行拼接 + Vision 真实子框（只认国泰的根因修复）
for sym in ["matchFundLine", "boundingBox(for:", '"（"', '"）"']:
    chk(sym in src, f"折行基金名修复缺 {sym}")
# dsh-my-funds(MIT) 容错表移植 P0
for sym in ["repairSigns", '"．"', '"％"', "\\u{2212}", "n.v / 100"]:
    chk(sym in src, f"dsh容错表缺 {sym}")
# 第五阶段（2026-12-25 六项）：键盘完成/点空白收、昨日收益+收益日历、费率表头、
# 饼图点选动画、补录投票合并清提示、warn 不算没看清
for sym in ["pendingFocused", "昨日收益", "ProfitCalendarView", "收益日历",
            "管理 托管 销售", "feeNum", "selectedCode", "pickSlice",
            "已补充完成", "supplementNote", "nav_history", "dailyProfits"]:
    chk(sym in src, f"第五阶段缺 {sym}")
chk('h?.amount?.flag != ""' not in src and 'p?.plan?.flag != ""' not in src,
    "warn 不许再当没看清（holdIssue/planIssue 只认缺失或 bad）")
chk(any(len(f.get("nav_history", [])) >= 40 for f in limits.get("funds", {}).values()),
    "包内 limits.json 缺历史净值 nav_history")
# 识别六视频验证修复：补认查 warn+合计、total 只认页眉路、拼接裁吸顶 20%/阈值 0.04
for sym in ["abs(sum - total.value)", "hasHeader", "top.votes == 1", "lineConf"]:
    chk(sym in src, f"识别修复缺 {sym}")
chk("0.20)" in src and "bestErr > 0.04" in src, "拼接须裁吸顶 20% + 误差阈值 0.04")

# ImportView 不许重复定义（2026-12-25 曾被编辑拼成双份, 未构建未发现）
_imp = (root/"Sources/Views/ImportView.swift").read_text()
chk(_imp.count("private func handlePicked") == 1 and _imp.count("struct ImportView") == 1,
    "ImportView 重复定义（handlePicked/struct 应各一份）")
# 第 3 阶段 OCR 目录驱动重写（2026-12-25）：全市场字典匹配、未匹配点选、
# 周期识别、删整数倍对账、持仓/计划各自完整性
chk((root/"Resources/funds.json").exists(), "缺包内全市场字典 Resources/funds.json")
for sym in ["FundMatcher", "UnmatchedFund", "parseCycle", "unmatchedSection",
            "pendingSnapshotCard", "ensureCatalog", "chosenCycle"]:
    chk(sym in src, f"目录驱动 OCR 缺 {sym}")
chk("expectedCodes" not in src, "持仓/计划互为期望集 expectedCodes 须已移除")
chk("对不上" not in (root/"Sources/Views/HomeView.swift").read_text(),
    "主页整数倍对账卡须已删除")
chk("OCRParser.companies" not in src and "unknownClass" not in src,
    "17 公司写死/排除法须已移除")

# 第 4 阶段（2026-12-25 全面完善）：手动记账/市场主题/每日涨跌本地通知
chk((root/"Resources/themes.json").exists(), "缺包内主题分类 Resources/themes.json")
for sym in ["RecordTradeView", "TradeListView", "PlanEditListView", "记一笔",
            "addTrade", "confirmPendingTrades", "deleteTrade", "updatePlan",
            "effectiveMarketThemes", "themeFunds", "searchFunds",
            "DailyProfitAlert", "dailyProfitSummary", "lastDailyProfitKey",
            "每日涨跌提醒", "市场页展示主题", "天天基金渠道"]:
    chk(sym in src, f"第4阶段缺 {sym}")
chk("Watch" not in src and "watchOS" not in src, "用户明确不要 Watch 版")

if errs:
    print("PREFLIGHT FAIL"); [print("-",e) for e in errs]; sys.exit(1)
print("preflight ok")