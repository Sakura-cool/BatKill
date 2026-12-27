# BatKill — 项目知识库

**更新日期:** 2026-12-27
**版本:** v0.2.9（CHANGE-111/112：一次性「更新概览」窗口 + 应用内说明书改为可滚动并按实现重写；上一版 v0.2.8 未发布内容一并包含：幽灵待恢复记录修复 + 幽灵勾选修剪 + 推荐充电器功率 + 门控文案与功率门控；生产版本 v0.2.7 @ `9352ee7`）
**技术栈:** Swift 5 / SwiftUI / AppKit / IOKit / Combine / AuthorizationServices
**目标系统:** macOS 14.0+ (arm64 + x86_64)
**Bundle ID:** com.batkill.app

## 概述

菜单栏常驻工具，电池供电时自动终止用户勾选的软件，接入交流电时自动恢复。附带实时硬件温度监控、风扇控制与自动更新功能。

## 功能

- **电池时自动停止** — Mac 切换到电池供电后，自动终止用户勾选的软件（30秒延迟，智能去抖）
- **接入交流电自动恢复** — 插上电源后，自动重新启动被终止的软件
- **智能电源队列** — 快速插拔电源时合并中间状态，仅对最终状态执行操作；操作完成后冷却间隔
- **单实例运行** — 重复启动会自动聚焦已有实例
- **零依赖** — 纯 `swiftc` 编译，仅使用 Apple SDK
- **双语支持** — 英文 / 简体中文
- **CPU 温度监控** — 实时显示各核心温度（通过 SMC 读取，P-Core / E-Core 动态命名）
- **风扇控制** — 查看风扇转速，手动调节转速或切换自动/手动模式（0-1200 RPM 步进 100，1200+ 步进 1）
- **风扇预设** — 保存/加载/删除风扇配置方案，内置「自动模式」预设，UserDefaults 持久化
- **温度阈值保护** — 可设置 CPU 温度阈值（60-120°C），超过后自动将风扇交还系统控制
- **温度刷新间隔** — 温度窗口内设置「整轮刷新秒数」（1-9 整数，默认 6）：输入即生效；**仅窗口打开期间生效**，关闭窗口即恢复程序默认（电池感知）刷新值；再次打开自动按持久化值生效（key `temperatureRefreshSeconds`，v0.2.3）
- **过温守护** — 超过阈值时锁定手动模式，已授权时自动恢复风扇自动模式
- **动态 CPU 命名** — 通过 sysctl 获取核心拓扑，自动分配 P-Core/E-Core 标签
- **系统信息** — 显示 CPU 型号、内存容量、磁盘容量
- **温度角标** — 设置图标上叠加实时 CPU 温度值
- **已选/待恢复列表** — 独立弹窗管理已选程序和待恢复程序
- **状态栏通知** — 电源切换时在菜单栏下方显示简短通知
- **推荐充电器功率** — 接电时弹出窗口电源行在「实际输入 / 额定」**同一行右对齐**显示本机最低推荐功率（如 `推荐 ≥67W`）：按 `sysctl hw.model` 查内置机型表（14 英寸 Pro 67W、16 英寸 Pro 140W、Air 13 英寸 30W / 15 英寸 35W；2026 机型用 Apple 明文最小值 70W / 94W / 60W），未收录机型不显示（v0.2.8，`RecommendedCharger.swift`；窗口宽度保持 260pt，英文侧显示 `≥67W` + `help` 完整口径）
- **门控暂停文案** — 自动恢复被拦住时，弹出窗口说明句按原因分档（8 档：电量不足 / 用户暂停 / 电源接触不良 / 功率不足 / 暂未读取 / 正在读取 / 未在供电 / 读取失败），两个等待态另加一行「待读取到…再判定」并用中性 `bolt.slash`（符号 + 灰色 `.secondary`，CHANGE-106 `explanationIconTint`），其余用橙色警告三角（v0.2.8，`gatePausedExplanation` / `gatePausedNextStep`；全表见 `versions/v0.2.8/product/gate-copy-matrix.md`）
- **功率不可用门控 + 显示口径** — 接电恢复前按实测分三档，**判据是总功率**（多充电器为 `PowerDistribution.IPDInputPower` 汇总、单充电器即握手 `AdapterDetails.Watts`；CHANGE-102），实时 `SystemPowerIn` 只用于显示（它本身就是各输入之和）：总功率读不到 → `.chargerPowerUnread`「暂未读取到充电器充电功率」（+「待读取到功率后再进行判定」）；总功率 <5W **或总功率够但电池电流读不到**（且未放电）→ `.chargerPowerPending`「正在读取充电器功率」（+「待读取到电量变化信息后再进行判定」，均中性图标，等待观察拿到电流详情再判定）；电池在放电（`InstantAmperage < -50mA`，无论总功率多大）→ `.chargerNotSupplying`「充电器未在供电」（警告三角，不放行，并**挂起选中程序** + 角落通知「充电器未在供电，请检查充电线」；AC 期间每 5s 值守复查，不只靠恢复请求，CHANGE-104）。等待态**满 90 秒判定失败** `.chargerPowerReadFailed`「充电器功率读取失败」+ 角落通知「本次充电存在异常，请检查充电器与连接」，**不放行**，之后每 5s 复查读数、**恢复可用即自动重判**（回到等待态时重计 90s）；总功率 ≥5W 且**已读到电池电流**、未在放电，经 3s 复检才清门控；多充电器时弹窗额定列展示系统选举 `BestAdapterIndex` 指向的适配器握手（**不取最低**），判定日志补「N 个适配器」；**功率不足的判定不看电量、动作加电量**（CHANGE-103/105）：总功率 < 推荐×50% 即判功率不足（`chargerIsInsufficient` 只看功率）；电量 <20% → 门控文案「充电器功率不足，n 个应用恢复暂缓」+「更换更大功率的充电器后将自动恢复」+ 由 `chargerPowerDispatch` 挂起选中程序（与电池态同一条终止路径，已挂起不重复）；电量 ≥20% → 不置门控、弱充电器照常依次恢复，弹窗只多一行中性提示「充电器功率较小，恢复时间将延长」（`chargerInsufficiencyHintVisible`）；插拔多充电器中的一个不翻转 AC 状态，故 AC 期间每 5s 跑 `evaluateChargerPowerWatch` 订阅适配器变化（留存的弱充电器 → 挂起，总功率达标 → 3s 复检恢复）；功率显示低于 0.01W 一律显示 `-`（v0.2.8，CHANGE-094/095/102，`chargerHoldReason` / `batteryIsDraining` / `ChargerAdapterSelector`）
- **门控日志留档供电端口** — 门控两条判定日志追加「供电端口 USB-C@3（协商 65W）」：从 `AppleSmartBattery/PortControllerInfo`（只有 `PortControllerMaxPower > 0` 的口在供电）配合 USB-C / MagSafe 端口节点 `PortDescription` 解析，方便换充电器 / 换口测试时对上号；**握手读不到时以该口的协商功率补位参与判定**（`chargerPowerEvidence`，不覆盖握手、不新增文案；用户口径 ①~⑤ 结构不变）（v0.2.8，CHANGE-099/100，`ChargerPortReader`）
- **充电器功率不足门控** — **判定不看电量、动作加电量**（v0.2.8，CHANGE-093/095/103/105）：总功率（多充电器为各输入之和）< 本机推荐最小功率 × 0.5 即判功率不足（`chargerIsInsufficient` 只看功率）；电量 **< 20%** → 门控文案「充电器功率不足，n 个应用恢复暂缓」+「更换更大功率的充电器后将自动恢复」+ 由 `chargerPowerDispatch` 判为**挂起选中程序**；电量 **≥20%** → 门控不成立、弱充电器照常依次恢复，弹窗只多一行「充电器功率较小，恢复时间将延长」（`chargerInsufficiencyHintVisible`，不拦恢复）（与电池态同一条 `killSelected` 路径，`pendingRestoreCount > 0` 时不重复终止），电量 ≥20% 时什么都不做、弱充电器照常依次恢复；插拔多充电器中的一个不翻转 AC 状态，由 AC 期间每 5s 的 `evaluateChargerPowerWatch` 订阅（留存的弱充电器 → 挂起，总功率达标 → 3s 复检恢复）；未收录机型 / 读不到功率不判定（不误拦）
- **幽灵记录自愈** — 待恢复列表中无法恢复的路径（非 `.app` 且不在应用列表）在恢复失败后自动清除并记 `清除不可恢复记录`，徽标可归零；`selectedAppPaths` 中磁盘上已不存在的路径在列表刷新时自动修剪（v0.2.8，BUG-010）
- **充电器功率显示** — 接电时状态栏弹出窗口在交流电图标后显示「充电器实际输入 / 额定」功率（如 `26.69W / 65W`，**实际输入 0.01W 精度**）：**仅在弹出窗口打开期间采样、每 1s 刷新一次**，关闭面板或电池供电时完全不采样；**未就绪的一侧显示 `-` 占位（不显示 `0W`）**；**同时插多个充电器时「实际输入」是所有输入之和，「额定」取贡献最高那个适配器的握手功率**（`ChargerAdapterSelector.bestWatts` 按 `BestAdapterIndex`，残留项不选中）（v0.2.7/v0.2.8，`ChargerPowerProbe` 复用 `PowerLoadReader`；`MenuBarManager.onPopoverClose` 兜底停止循环；CHANGE-102）
- **自动更新** — 从 GitHub Release 检测并下载更新
- **更新概览窗口（v0.2.9）** — 更新后首次启动弹一次本次更新内容（场景 A，按钮「关闭」）；发现新版自动弹同一窗口（场景 B，按钮「稍后 / 立即更新」），手动点标题栏版本号发现新版同样先弹窗、不再直接下载；内容以**内置双语摘要**为主（`UpdateNotes.swift` 按版本号索引，离线可用），未收录版本回退 GitHub Release `body` 纯文本，都没有时用通用文案；以**版本号**为记忆单位（`lastShownOverviewVersion` / `lastNotifiedRemoteVersion`），关闭（按钮 / 红绿灯 / ⌘W）即写键，同一版本最多打扰一次，出现更新的版本再次提醒、依次循环
- **应用内说明书（v0.2.9）** — 设置页标题栏「?」打开，正文六节（电池省电 / 接电恢复 / 状态栏弹出窗口 / 硬件监控与风扇 / 更新 / 常见问题）中英逐条对齐；长文本放在 `NSTextView.scrollableTextView()`（只读可选 460×340、`scrollerStyle = .legacy` 滚动条常显）作为 `NSAlert.accessoryView`，打开后 0.3s 复位到顶部（BUG-013）

## 目录结构

```
BatKill/
├── Sources/
│   ├── App/                        # 应用入口与委托
│   │   ├── BatKillApp.swift           # @main SwiftUI 入口
│   │   ├── AppDelegate.swift          # 应用委托、电源队列、窗口管理
│   │   ├── AppDelegate+ChargerGate.swift # 充电器功率不足门控（v0.2.8，控 file_length）
│   │   ├── AppDelegate+WhatsNew.swift   # 更新概览窗口触发与记忆键（v0.2.9）
│   │   ├── UsageGuideText.swift        # 应用内说明书正文 + 滚动视图（v0.2.9）
│   │   └── CLIFanWriter.swift         # CLI 风扇写入（管理员提权通道）
│   ├── Core/                       # 基础工具
│   │   ├── Logger.swift               # 文件日志 (/tmp/batkill.log)
│   │   └── Extensions.swift           # Binding.onChange、Notification.Name 扩展
│   ├── Models/                     # 数据模型
│   │   ├── AppItem.swift              # AppItem、AppCategory
│   │   ├── FanPreset.swift            # FanPreset、FanPresetStore
│   │   ├── HardwareModels.swift       # 温度传感器、风扇信息、SMC 数据结构
│   │   ├── ThresholdStore.swift       # 温度阈值持久化存储
│   │   └── RefreshIntervalStore.swift # 温度刷新间隔持久化存储（1-9 秒，默认 6）
│   ├── Services/                   # 业务逻辑层
│   │   ├── BatteryMonitor.swift       # IOKit 电源状态监听
│   │   ├── ProcessKiller.swift        # 终止/恢复应用、启动代理、后台服务
│   │   ├── ProcessKiller+Restore.swift # 批量恢复入口（v0.2.8 拆出，控 file_length）
│   │   ├── RecommendedCharger.swift   # 按机型查最低推荐充电功率（v0.2.8）
│   │   ├── UpdateNotes.swift          # 内置双语更新摘要表 + 去重判定（v0.2.9）
│   │   ├── AppLister.swift            # 应用发现（.app、LaunchAgents、brew services）
│   │   ├── HardwareMonitor.swift      # SMC 连接与读写核心
│   │   ├── TemperatureReading.swift   # 温度传感器键映射与解码
│   │   ├── FanController.swift        # 风扇读写与管理员授权
│   │   ├── LocalizationManager.swift  # 中英双语翻译管理
│   │   └── Updater.swift              # GitHub Release 版本检测与更新
│   ├── Views/                      # SwiftUI 视图
│   │   ├── SettingsView.swift         # 主设置窗口
│   │   ├── AppRowView.swift           # 应用列表行组件
│   │   ├── SelectedAppsSheet.swift    # 已选应用列表弹窗
│   │   ├── PendingRestoreSheet.swift  # 待恢复应用列表弹窗
│   │   ├── PopoverView.swift          # 菜单栏弹窗
│   │   ├── TemperatureView.swift      # 温度监控窗口
│   │   ├── RefreshInterval.swift      # 刷新间隔策略（电池感知默认 + 整轮秒数→tick 换算）
│   │   ├── RefreshIntervalSection.swift # 刷新间隔设置区块（v0.2.3）
│   │   └── ThermalWarningBanner.swift   # 过温警告横幅（v0.2.3 由 TemperatureView 抽出）
│   └── UI/                         # 系统级 UI
│       └── MenuBarManager.swift       # NSStatusItem、角标渲染、右键菜单、通知面板
├── Tests/                          # 单元测试
│   ├── Sources/
│   │   ├── TestMain.swift              # 测试入口点
│   │   ├── Core/
│   │   │   ├── TestFramework.swift     # 轻量级测试框架
│   │   │   └── ExtensionsTests.swift  # Binding.onChange 测试
│   │   ├── Models/
│   │   │   ├── AppItemTests.swift      # AppItem Codable 测试
│   │   │   ├── FanPresetTests.swift    # FanPreset/FanPresetStore 测试
│   │   │   ├── HardwareModelsTests.swift # 硬件模型测试
│   │   │   ├── ThresholdStoreTests.swift # 温度阈值测试
│   │   │   └── RefreshIntervalStoreTests.swift # 刷新间隔存储测试
│   │   └── Services/
│   │       └── LocalizationTests.swift # 国际化测试
│   └── run_tests.sh                # 测试运行脚本
├── Resources/
│   ├── Info.plist
│   └── AppIcon.icns
├── Sources/                      # 源代码
├── Tests/                        # 单元测试
├── .build/                       # 编译输出（.app，带架构后缀）
├── .package/                     # 发版打包（.dmg，带架构后缀）
├── build.sh                      # swiftc 编译脚本，无需 Xcode
├── generate_icon.sh
└── AGENTS.md                     # 项目知识库
```

## 快速定位

| 任务 | 文件 | 入口 |
|------|------|------|
| 电源切换时自动停止/恢复 | `App/AppDelegate.swift` | `queuePowerAction()` / `processNextPowerAction()` |
| 电源状态检测 | `Services/BatteryMonitor.swift` | `checkPowerState()` (IOKit) |
| 杀掉应用 | `Services/ProcessKiller.swift` | `killSelected()` → `terminate()` |
| 恢复被杀的软件 | `Services/ProcessKiller.swift` | `restoreKilledApps()` → `restoreSingleApp()` |
| 发现已安装应用 | `Services/AppLister.swift` | `buildAppList()` |
| SMC 温度读取 | `Services/TemperatureReading.swift` | `readTemperatures()` |
| SMC 风扇读取 | `Services/FanController.swift` | `readFans()` |
| 风扇写入 (需管理员) | `Services/FanController.swift` | `setFanSpeedWithAdmin()` |
| 管理员授权 | `Services/FanController.swift` | `requestAdminAuth()` |
| SMC 连接 | `Services/HardwareMonitor.swift` | `open()` / `readKeyData()` / `writeBytes()` |
| 温度窗口 | `Views/TemperatureView.swift` | `TemperatureView` (SwiftUI) |
| 温度刷新间隔 | `Views/RefreshIntervalSection.swift` + `Models/RefreshIntervalStore.swift` | `TemperatureRefreshIntervalStore` / `refreshTickInterval` |
| 风扇预设管理 | `Models/FanPreset.swift` | `FanPresetStore` (UserDefaults) |
| 角标数字 | `App/AppDelegate.swift` | `refreshBadge()` |
| 更新概览窗口（A 更新后 / B 发现新版） | `App/AppDelegate+WhatsNew.swift` + `Views/WhatsNewView.swift` | `maybeShowPostUpdateOverview()` / `maybeShowUpdateAvailable(remote:force:)` / `showWhatsNewWindow(version:…)` / `recordWhatsNewShown()` |
| 更新摘要与去重判定 | `Services/UpdateNotes.swift` | `notes(forVersion:)` / `shouldShowPostUpdate(current:lastShown:)` / `shouldNotifyUpdate(remote:current:lastNotified:)` |
| 应用内说明书 | `App/UsageGuideText.swift` | `usageGuideText()` / `usageGuideScrollView()` / `titleBarHelpClicked()` |
| 充电器功率显示（弹出窗口） | `Services/ChargerPowerProbe.swift` + `Views/PopoverView.swift` | `ChargerPowerProbe.start()` / `stop()` / `sample()` |
| 推荐充电器功率（按机型） | `Services/RecommendedCharger.swift` | `minimumWatts(forModel:)` / `label(forModel:)` / `currentLabel` |
| 功率不足挂起 / 插拔订阅 | `Sources/App/AppDelegate.swift` + `Sources/App/AppDelegate+ChargerGate.swift` | `chargerPowerDispatch` / `suspendSelectedForChargerHold(reason:context:)` / `restoreAfterChargerSuspension` / `evaluateChargerPowerWatch` |
| 多充电器选择 / 总功率判定 | `Services/ChargerAdapterSelector.swift` | `bestWatts(entries:bestIndex:)` / `totalWatts(ipdInputMilliwatts:bestAdapterWatts:)` / `isMultiCharger(count:)` |
| 门控暂停文案 | `Services/RestoreScheduler.swift` | `gatePausedExplanation(reason:count:translate:)` |
| 充电器功率门控（不足 / 未读取 / 读取失败） | `App/AppDelegate+ChargerGate.swift` + `Services/RestoreScheduler.swift` | `isChargerInsufficiencyHoldActive` / `holdAutoRestoreForChargerPower(context:)` / `holdAutoRestoreForUnusableChargerPower(context:)` / `shouldClearChargerPowerGate(declining:)` / `chargerIsInsufficient(ratedWatts:recommendedWatts:tolerance: = 0.5)` / `chargerHoldReason(inputWatts:amperageMilliamps:)` / `batteryIsDraining(amperageMilliamps:threshold:)` / `isChargerPowerWaitReason` / `armChargerPowerWaitTimer` / `judgeChargerPowerReadFailed` / `gatePausedNextStep` |
| 幽灵记录判定 / 清除 | `Services/RestoreScheduler.swift` + `Services/ProcessKiller.swift` | `isRestorablePath(_:in:)` / `clearUnrestorablePath(_:)` |
| 国际化文案 | `Services/LocalizationManager.swift` | `translate(_:_:)` / `loc(_:_:)` |
| 被杀应用的持久化列表 | `Services/ProcessKiller.swift` | `killedRestorePaths` (UserDefaults) |
| 用户勾选持久化 | `Services/AppLister.swift` | `selectedPaths` (UserDefaults) |

## 约定

- **无 Xcode 工程** — 通过 `build.sh` 调用 `swiftc` 编译
- **Parse-as-library** — 主入口为 `@main struct BatKillApp` (SwiftUI App)
- **LSUIElement = true** — 仅菜单栏，无 Dock 图标（设置窗口通过代码打开）
- **文件日志** → `/tmp/batkill.log`，带时间戳
- **零外部依赖** — 仅使用 Apple SDK
- **国际化** — 英文 + 简体中文，所有面向用户的文案使用 `lm.translate(en, zh)`
- **UserDefaults key**: `killedRestorePaths`, `selectedAppPaths`, `knownSystemPaths`, `autoKillEnabled`, `appLanguage`, `fanPresets`, `activeFanPresetId`, `cpuTemperatureBadge`, `temperatureThreshold`, `temperatureRefreshSeconds`, `lastShownOverviewVersion`, `lastNotifiedRemoteVersion`
- **电源动作队列** — 通过合并中间状态实现去抖 + 操作完成后冷却延时（30秒延迟），禁止内联调用
- **管理员授权** — 通过 `AuthorizationServices` 实现一次性会话授权（`AuthorizationCreate` + `AuthorizationCopyRights`）
- **SMC 写入** — 风扇转速 `fpe2` 类型需 ×4 写入；`flt` 类型使用 Float32 编码
- **代码风格** — **SwiftLint 是唯一风格门禁**（`.swiftlint.yml` 已接入 `build.sh` / `Tests/run_tests.sh` 的 `--strict` 模式）。**swift-format 不是本项目风格工具**：项目无 `.swift-format` 配置，其默认 2 空格缩进与项目 4 空格规范冲突，禁止用 `swift-format --in-place` 批量重排代码（会产生大量无关 diff）

## 单元测试

- **测试框架** — 轻量级自定义框架（`Tests/Sources/Core/TestFramework.swift`），无需 XCTest
- **测试范围** — 模型层（AppItem、FanPreset、HardwareModels、ThresholdStore、RefreshIntervalStore）、刷新间隔换算纯函数和基础工具（Extensions、Localization）
- **运行命令** — `bash Tests/run_tests.sh`
- **测试数量** — **1071** 个断言（v0.2.9 新增 `UpdateNotesTests` 95 断言 + `TemperatureReadingTests` 9 断言（BUG-017 Intel 温度计算）：版本号规范化、内置摘要表结构（v0.2.9 三组 2/1/4 中英对齐）、两个去重判定纯函数、脏记忆键视为从未展示过、通用兜底串；v0.2.8 新增 `RecommendedChargerTests`、`ChargerPortReaderTests`、`ChargerAdapterSelectorTests`、`ChargerPowerDispatchTests`、`isRestorablePath` / `pruneMissingSelections` / 门控文案用例；v0.2.7 新增 `ChargerPowerProbeTests`：功率格式/降级占位/立即采样 + 1s 周期刷新/取消/电池态不采样），覆盖 Codable 编解码、UserDefaults 持久化、枚举值、计算属性等

## 反模式（禁止）

- **禁止** 绕过电源队列直接调用 `killSelected()`/`restoreKilledApps()` — 必须通过 `AppDelegate` 的 `queuePowerAction()`
- **禁止** 屏蔽 `isOnBattery` 变化 — 快速插拔已由队列的合并机制处理（`pendingPowerAction` 覆盖写入）
- **禁止** 无充分理由引入外部依赖 — 零依赖是目标
- **禁止** 移除 `trackForRestore` 路径 — UI 手动停止也应追踪（除非明确不需要）
- **禁止** 在电源过渡逻辑中使用 `as any`/`@ts-ignore` 等 — Swift 类型安全是语言特性
- **禁止** 绕过管理员授权直接调用 SMC 写入 — 必须通过 `setFanSpeedWithAdmin()` / `setFanModeWithAdmin()`
- **禁止** 在 `showSettingsWindow()` 中遗漏 `@EnvironmentObject` — ContentView 需要全部环境对象

## SMC 传感器映射 (Apple Silicon)

有效 Tp 键通过动态扫描 Tp01-Tp0D 确定（跳过已知缺失的 Tp03/Tp07），按顺序分配：
- P-Core 1~N → 前 N 个有效键
- E-Core 1~M → 后 M 个有效键
- CPU P-Core Aggregate → 所有 P-Core 传感器平均值
- E-Core Aggregate → 独立键 (Tp0b)

## 命令

```bash
# 编译 (当前架构)
bash build.sh
open .build/arm64/BatKill-arm64.app    # 或 arch 对应路径

# 交叉编译 (x86_64)
bash build.sh --arch x86_64

# 双架构编译
bash build.sh --all

# 发版打包 (编译 + DMG)
bash build.sh --dmg
# .package/arm64/BatKill-arm64.dmg

# 双架构 + 发版
bash build.sh --all --dmg

# 查看日志
tail -f /tmp/batkill.log

# 运行单元测试
bash Tests/run_tests.sh
```

## 注意事项

- `pendingPowerAction: Bool?` 编码三种状态：`nil` = 无等待，`true` = 电池动作（停止），`false` = 交流电动作（恢复）
- `isKilling`/`isRestoring` 仅用于 UI 指示，队列内部使用 `powerActionInProgress` 做互斥
- `checkPowerState()` 同时通过 IOKit 回调和轮询定时器触发（双重保障）
- 恢复列表 `killedRestorePaths` 只记录**成功终止**的软件
- 风扇预设存储在 UserDefaults 中（key: `fanPresets`），支持保存/加载/删除/激活
- 管理员授权通过 `dlsym` 动态加载 `AuthorizationExecuteWithPrivileges`（已废弃 API，不在 Swift 头文件中）
