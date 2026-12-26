# BatKill

macOS 菜单栏工具 — 电池供电时自动终止指定软件，接入交流电时自动恢复。附带实时硬件温度监控与风扇控制。

## 功能特性

- **电池自动停止** — Mac 切换到电池供电后，自动终止用户勾选的软件（30秒延迟，智能去抖）
- **接入交流电自动恢复** — 插上电源后，自动重新启动被终止的软件
- **充电器功率显示** — 弹出窗口显示「充电器实际输入 / 额定」（实际输入 0.01W 精度，仅弹窗打开期间每秒采样）
- **推荐充电功率** — 按机型显示「推荐 ≥67W」（14" Pro 67W / 16" Pro 140W / Air 30-35W），未收录机型不猜值
- **充电器门控** — 功率不可用（读不到 / 太低 / 插着却在放电）时不自动恢复，文案分档并说明原因；满 90 秒判读取失败仍不放行，读数恢复即自动重判
- **功率不足保护** — 总功率低于推荐的一半时提示更换充电器；电量 <20% 时挂起选中程序，换上够用的充电器后自动恢复
- **多充电器** — 同时插多个充电器时按总功率判定，「额定」展示贡献最大的那枚
- **智能电源队列** — 快速插拔电源时合并中间状态，仅对最终状态执行操作
- **单实例运行** — 重复启动会自动聚焦已有实例
- **零依赖** — 纯 `swiftc` 编译，仅使用 Apple SDK，无需 Xcode
- **双语支持** — 英文 / 简体中文
- **CPU 温度监控** — 实时显示各核心温度（P-Core / E-Core 动态命名）
- **风扇控制** — 查看转速，手动/自动模式切换（0-1200 RPM 步进 100，1200+ 步进 1）
- **手动双模式** — 手动模式分「定速」（固定转速）与「调速」（温度-转速曲线：0~阈值每 10°C 一档，温度区间线性插值，超阈值交还系统）
- **模式切换即时生效** — 切换定速/调速/自动时立即完成一次该模式设定，无需再手动操作
- **生效状态徽标** — 模式切换行实时显示「已生效 / 生效中 / 已恢复自动」图标状态（按设定值与实际转速收敛判定）
- **调速曲线编辑** — 曲线图可视化（X 轴温度/Y 轴转速），点击节点输入转速、拖拽节点快速调整，转速随温度平滑过渡
- **风扇预设** — 保存/加载/删除风扇配置方案，记忆每把风扇的手动子模式与调速曲线，激活时联动展示对应设置
- **温度阈值保护** — 可设置 CPU 温度阈值（60-120°C），超过后自动将风扇交还系统控制
- **过温守护** — 超过阈值时锁定手动模式，自动恢复风扇自动模式
- **转速实时刷新** — 打开温度窗口后每 ~1s 刷新转速显示（不依赖模式选择，关闭窗口停止读取）
- **sudo 免密写入通道** — 一次性授权安装 `batkill-fan` 提权 CLI + sudoers 规则，之后风扇写入零弹窗、真实生效（macOS 27 替代失效的 AEWP）
- **系统信息** — 显示 CPU 型号、内存容量、磁盘容量
- **温度角标** — 设置图标上叠加实时 CPU 温度值
- **已选/待恢复列表** — 独立弹窗管理已选程序和待恢复程序
- **状态栏通知** — 电源切换时在菜单栏下方显示简短通知
- **自动更新** — 从 GitHub Release 检测并下载更新

## 系统要求

- macOS 14.0+ (Sonoma)
- Apple Silicon (arm64) 或 Intel (x86_64)

## 编译与运行

```bash
git clone https://github.com/Sakura-cool/BatKill.git && cd BatKill
bash build.sh                    # 编译（输出 .build/arm64/BatKill-arm64.app）
open .build/arm64/BatKill-arm64.app
```

**发版打包（DMG）：**

```bash
bash build.sh --dmg              # 编译 + DMG 打包
# 输出 .package/arm64/BatKill-arm64.dmg
```

> **打包分工**：发布产物以 CI（GitHub Actions，`v*` tag 触发）为准；本地 `build.sh --dmg` 仅用于当前平台调试/适配验证（见共享工程规范「构建与打包分工」）。

## 使用说明

1. 启动 BatKill — 菜单栏出现电池图标
2. **左键点击图标** → 弹窗显示电池状态和快捷操作
3. **点击温度图标** → 打开硬件监控窗口（CPU 温度、风扇控制、预设管理）
4. **点击「设置」** → 勾选需要在电池时自动停止的软件
5. **右键点击图标** → "显示窗口" 打开设置 / "退出" 关闭程序

电池状态下：勾选的运行中软件会被终止。接入交流电后：被终止的软件会自动恢复。

## 调试日志

```bash
tail -f /tmp/batkill.log
```

## 项目结构

```
Sources/
├── App/                        # 应用入口与委托
│   ├── BatKillApp.swift           # @main SwiftUI 入口
│   ├── AppDelegate.swift          # 应用委托、电源队列、窗口管理
│   ├── AppDelegate+ChargerGate.swift # 充电器门控（判定/挂起/恢复/5s 值守）
│   ├── UsageGuideText.swift       # 内置使用说明文案
│   ├── BatKillFanCLI.swift        # batkill-fan 提权 CLI 入口（sudo 通道）
│   └── CLIFanWriter.swift         # CLI 风扇写入参数解析与白名单校验
├── Core/                       # 基础工具
│   ├── Logger.swift               # 文件日志 (/tmp/batkill.log)
│   └── Extensions.swift           # Binding.onChange、Notification.Name 扩展
├── Models/                     # 数据模型
│   ├── AppItem.swift              # AppItem、AppCategory
│   ├── FanPreset.swift            # FanPreset、FanPresetStore
│   ├── FanCurve.swift             # 温度-转速曲线模型与 FanCurveStore
│   ├── HardwareModels.swift       # 温度传感器、风扇信息、SMC 数据结构
│   └── ThresholdStore.swift       # 温度阈值持久化存储
├── Services/                   # 业务逻辑层
│   ├── BatteryMonitor.swift       # IOKit 电源状态监听
│   ├── RestoreScheduler.swift     # 门控原因/文案/功率判定纯函数（可单测）
│   ├── PowerLoadReader.swift      # 实时输入 / 总功率 / 电池电流读取
│   ├── ChargerPowerProbe.swift    # 弹窗打开期间的充电功率采样
│   ├── ChargerAdapterSelector.swift # 多充电器：最佳适配器选择 / 总功率汇总
│   ├── ChargerPortReader.swift    # 供电端口识别与日志留档
│   ├── RecommendedCharger.swift   # 按机型查推荐充电功率
│   ├── ProcessKiller.swift        # 终止/恢复应用、启动代理、后台服务
│   ├── AppLister.swift            # 应用发现（.app、LaunchAgents、brew services）
│   ├── HardwareMonitor.swift      # SMC 连接与读写核心
│   ├── TemperatureReading.swift   # 温度传感器键映射与解码
│   ├── FanController.swift        # 风扇读写（sudo 免密通道）
│   ├── FanInstallManager.swift    # batkill-fan 一次性安装 + sudoers 规则
│   ├── LocalizationManager.swift  # 中英双语翻译管理
│   └── Updater.swift              # GitHub Release 版本检测与更新
├── Views/                      # SwiftUI 视图
│   ├── SettingsView.swift         # 主设置窗口
│   ├── AppRowView.swift           # 应用列表行组件
│   ├── SelectedAppsSheet.swift    # 已选应用列表弹窗
│   ├── PendingRestoreSheet.swift  # 待恢复应用列表弹窗
│   ├── PopoverView.swift          # 菜单栏弹窗
│   ├── FanFixedSpeedControls.swift# 定速控制（滑块 + 0.1s 延迟生效）
│   ├── FanCurvePanel.swift        # 调速曲线编辑器（节点编辑/拖拽）
│   ├── FanStatusBadge.swift       # 模式切换行生效状态徽标
│   ├── SavePresetSheet.swift      # 保存预设弹窗（三模式预览）
│   ├── AdminGateOverlay.swift     # 未授权蒙版 + 启用风扇控制
│   ├── RefreshInterval.swift      # 刷新间隔常量（含 debounce 常量）
│   └── TemperatureView.swift      # 温度监控窗口
└── UI/                         # 系统级 UI
    └── MenuBarManager.swift       # NSStatusItem、角标渲染、右键菜单、通知面板
Tests/
├── Sources/                    # 单元测试（967 用例，自研轻量框架）
│   ├── Models/                    # AppItem/FanPreset/FanCurve/ThresholdStore/HardwareModels
│   ├── Services/                  # FanController/FanInstallManager/HardwareMonitor/Updater/TemperatureReading/ProcessKiller 等
│   └── integration/               # 集成测试（风扇通道 / 更新通道，零依赖 bash）
docs/
└── USAGE.md                   # 简易使用说明书
```

## 许可

MIT
