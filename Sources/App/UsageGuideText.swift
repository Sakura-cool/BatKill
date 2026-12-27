//  UsageGuideText.swift
//  BatKill
//
//  Body of the in-app usage guide shown by the settings window's help button.
//  Extracted from `AppDelegate` (which hit SwiftLint's 1000-line file_length
//  gate) and kept alongside the other App-layer presentation helpers.
//
//  Structure follows the implementation as of v0.2.9: six numbered sections
//  (battery saver, restoring on AC, status-bar popover, hardware monitor and
//  fans, updates, FAQ). Copy must match the shipped behaviour — the gate
//  wording mirrors `versions/v0.2.8/product/gate-copy-matrix.md`.
//  Mirrors docs/USAGE.md minus the installation section (the app is already
//  installed when this guide is reachable).

import AppKit

extension AppDelegate {
    /// Compact usage-guide body, organised into six sections so the scrollable
    /// alert reads as a guide rather than a wall of text. Split in two so each
    /// function stays under SwiftLint's 130-line body limit.
    func usageGuideText() -> String {
        localizationManager.translate(usageGuideTextEN(), usageGuideTextZH())
    }

    /// English half of `usageGuideText()` (same structure as the Chinese half).
    private func usageGuideTextEN() -> String {
        """
        Battery saver (auto-stop)
        1. Right-click the menu-bar battery icon -> Show Window, then tick the apps to stop on battery
        2. Pick a pause method per app: Suspend / Graceful quit / Force quit
           - Suspend: freezes the process and thaws it exactly on AC; keeps all state,
             saves less power
           - Graceful quit: lets the app save and exit, then relaunches it on AC
           - Force quit: ends it immediately; saves the most power, keeps no state
        3. Unplug: ticked apps are handled after 30 seconds. Replug: they restore automatically
        4. Fast plug/unplug cycles are merged and only the final power state runs
        5. Core system components (Dock / Finder / WindowServer ...) never appear in the list

        Restoring on AC
        1. Default is sequential: one app at a time, spaced about 2-10 seconds by current CPU load
        2. Three manual entry points
           - Settings "Restore Sequentially": restores the pending list one by one
           - Settings "Bulk Quick Restore": restores everything at once, may stutter (asks first)
           - "Restore" on a pending row: restores just that app, bypassing the auto-restore gate
        3. The gate only holds automatic restores
           - Battery below 20%: restores pause and resume once it reaches 20%
           - Charger too weak: total power under half of this Mac's recommended value.
             It only holds while the battery is below 20%; from 20% up the popover just adds
             "restore time extended" and nothing is held
           - Charger power unreadable: on hold with a hint of what it is waiting for, for up to
             90 seconds. After that it reports "charger power unreadable" plus a corner notice
             "this charge looks abnormal, check the charger and cable", then re-judges every
             5 seconds and releases as soon as a usable reading returns
           - Plugged in but still draining: "charger not supplying power" - restores pause, the
             ticked apps are suspended, and a corner notice asks you to check the cable.
             Everything clears and resumes once power actually flows
           - Unstable contact: 3+ power flips within 10 seconds raise a dialog with choices
        4. While held, the popover sentence names the reason
           (battery / weak charger / unstable contact / not supplying / reading)
        5. Supply is judged on the wattage the charger reports after identification (e.g. 65W),
           not on the 0.01W live input figure; with several chargers the sum of all inputs is used
        6. Pending records that can never be restored (not an .app and absent from the app list)
           are cleared automatically with a log line; selections whose path was deleted from disk
           are pruned on the next refresh

        Status-bar popover
        1. Power row: "AC Power" on AC, battery percentage on battery
        2. On AC it shows "delivered / rated" plus "Recommended >=67W"
           - Delivered keeps two decimals and refreshes once a second while the panel is open;
             sampling stops as soon as it closes
           - Right after plugging in, a side that is not ready shows "-", never 0
           - "Recommended >=67W" is the lowest wattage that keeps this Mac running without
             draining the battery, matched to the model
        3. The badge counts pending restores
        4. Quick action: "Kill Now" when nothing is pending (stops ticked apps that are running);
           it becomes "Restore Sequentially / Bulk Quick Restore" while apps are pending

        Hardware monitor and fan control
        1. Right-click the menu-bar battery icon -> Temperature Monitor for core temperatures and fan speeds
        2. First use: tap "Enable Fan Control" and enter the admin password once
        3. Each fan has three modes, applied immediately
           - Auto: hands control back to the system
           - Fixed: drag the slider, written after 0.1s
           - Curve: a temperature-to-speed curve; edit nodes by click or drag, written after 0.1s
        4. The badge next to the picker shows Applied / Applying
        5. Presets save the current layout and can be applied or deleted in one click
        6. Threshold guard: set 60-120 degrees C; above it fans return to the system and come back
           to your settings once it cools down

        Updates
        1. A check runs 30 seconds after launch. When a new version exists, the "What's New"
           window appears once per version, so the same release never nags you twice
        2. Clicking the version label in the settings title bar checks manually; a new version
           shows the same window first, and the download starts only after you press "Update Now"
        3. After updating, the first launch shows this version's notes once; closing it keeps it
           from coming back
        4. A newer release later on raises the notice again, and so on

        FAQ
        1. An app did not come back: make sure you are on AC with at least 20% battery,
           or press "Restore Sequentially"
        2. Restoring is slow: the sequential spacing grows with CPU load, which is expected
        3. "Charger not supplying power": check the cable and port, or use a bigger charger
        4. Fan settings do nothing: enable fan control first (needs the admin password once)
        5. Temperatures are missing: some models use different sensor keys, which is normal
        """
    }

    /// Chinese half of `usageGuideText()`.
    private func usageGuideTextZH() -> String {
        """
        一、电池省电（自动停止）
        1. 右键菜单栏电池图标 -> 显示窗口，勾选需要省电的软件
        2. 每个软件可选暂停方式：挂起 / 优雅退出 / 强制退出
           - 挂起：冻结进程、接电精确解冻，内存与状态全保留，省电较弱
           - 优雅退出：让软件自己落盘再退出，接电后重新启动
           - 强制退出：直接结束，最省电，不保留状态
        3. 拔掉电源 30 秒后按各自方式处理；插回电源自动恢复
        4. 快速插拔会合并，只按最终电源状态执行一次
        5. 系统核心组件（Dock / Finder / WindowServer 等）不会出现在列表里

        二、接电恢复
        1. 默认「依次恢复」：一次恢复一个，间隔按当前 CPU 占用约 2~10 秒
        2. 三个手动入口
           - 设置页「依次恢复」：按待恢复列表顺序逐个恢复
           - 设置页「批量快速恢复」：一次全部恢复，可能短暂卡顿（执行前确认）
           - 待恢复列表行内「恢复」：只恢复那一个，不受自动恢复门控限制
        3. 门控只拦自动恢复
           - 电量低于 20%：暂停恢复，充到 20% 后自动继续
           - 充电器功率不足：总功率不到本机推荐值的一半。电量低于 20% 才拦，
             电量 20% 以上只在弹窗多一行「充电器功率较小，恢复时间将延长」
           - 读不到充电器功率：暂缓并说明在等什么，最多等 90 秒；
             满 90 秒判「充电器功率读取失败」并在角落提示「本次充电存在异常，
             请检查充电器与连接」，之后每 5 秒复查，读到可用功率自动重判
           - 插着充电器却在放电：判「充电器未在供电」，暂停恢复并挂起选中程序，
             角落提示「充电器未在供电，请检查充电线」；真正供电后自动清并恢复
           - 电源接触不良：10 秒内电源翻转 3 次以上，按弹窗选择处理
        4. 被拦住时，弹窗说明句写明原因（电量 / 功率不足 / 接触不良 / 未在供电 / 读取中）
        5. 供电够不够看充电器识别后报出的功率（如 65W），不看 0.01W 的实时输入功率；
           插多个充电器时按各输入之和判断
        6. 永远恢复不了的待恢复记录（不是 .app 也不在应用列表）会自动清除并记日志；
           磁盘上已删除的旧勾选会在列表刷新时自动修剪

        三、状态栏弹出窗口
        1. 电源行：接电显示「交流电」，电池供电显示电量百分比
        2. 接电时显示「实际输入 / 额定」与「推荐 ≥67W」
           - 实际输入保留两位小数，面板打开期间每秒刷新，关闭即停止读取
           - 刚插上或读数未就绪时显示「-」，不会显示 0
           - 「推荐 ≥67W」是让本机正常使用且电池不放电所需的最低功率，按机型匹配
        3. 右上角徽标数字 = 待恢复数量
        4. 快捷按钮：没有待恢复时是「立即停止」（停止已勾选且在运行的软件）；
           有待恢复时切换为「依次恢复 / 批量快速恢复」

        四、硬件监控与风扇控制
        1. 右键菜单栏电池图标 -> 温度监控，查看各核心温度与风扇转速
        2. 首次使用风扇控制：点「启用风扇控制」并输入一次管理员密码
        3. 每把风扇三种模式，切换立即生效
           - 自动：交还系统控制
           - 定速：拖动滑块设定转速，0.1 秒后写入
           - 调速：按温度-转速曲线调速，点节点改值或拖拽，0.1 秒后写入
        4. 模式行徽标显示「已生效 / 生效中」
        5. 预设：保存当前布局，一键应用或删除
        6. 温度阈值保护：设 60~120°C，超过自动交还系统控制，降温后恢复用户设置

        五、更新
        1. 启动 30 秒后自动检查新版本；发现后弹出「更新内容」窗口，同一版本只提醒一次
        2. 设置页标题栏点版本号可手动检查；发现新版本同样先展示更新内容，
           点「立即更新」才开始下载
        3. 更新完成后首次启动展示一次本次更新内容，关闭后不再弹出
        4. 出现更新的版本时会再次提醒，依次循环

        六、常见问题
        1. 软件停止后没恢复：确认已接电、电量 ≥20%，或手动点「依次恢复」
        2. 恢复很慢：依次恢复的间隔随 CPU 占用变长，属正常
        3. 提示充电器未在供电：检查线材与接口，必要时换更大功率充电器
        4. 风扇设置不生效：先确认已启用风扇控制（需要一次管理员密码）
        5. 温度不显示：部分机型传感器键不同，属正常差异
        """
    }

    /// Shows the built-in usage guide in a modal alert. Content mirrors
    /// docs/USAGE.md minus the installation section (the app is already
    /// installed when this is reachable).
    @objc func titleBarHelpClicked() {
        let alert = NSAlert()
        alert.messageText = localizationManager.translate("BatKill Usage Guide", "BatKill 使用说明书")
        // The guide is long; informativeText has no scroll view and clips the
        // tail (v0.2.9 BUG-013), so the body goes in a scrollable accessory.
        alert.informativeText = ""
        alert.accessoryView = usageGuideScrollView()
        alert.alertStyle = .informational
        alert.addButton(withTitle: localizationManager.translate("OK", "知道了"))
        // The text view sizes itself to its content after the alert lays the
        // accessory out, which leaves the clip view scrolled into the middle;
        // reset it to the top once the sheet is actually on screen.
        if let scroll = alert.accessoryView as? NSScrollView {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        if let win = settingsWindow {
            alert.beginSheetModal(for: win)
        } else {
            alert.runModal()
        }
    }

    /// Scrollable body for the usage-guide alert (v0.2.9, BUG-013). `NSAlert`'s
    /// `informativeText` is laid out without a scroll view and clips whatever
    /// does not fit, so the guide is long enough to lose its tail. The text
    /// lives in a read-only, selectable text view inside an `NSScrollView`
    /// used as the alert's accessory view instead.
    func usageGuideScrollView() -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        // Overlay-style scrollers fade out until you scroll, which makes the
        // view look like plain clipped text; legacy keeps the bar on screen.
        scroll.scrollerStyle = .legacy
        scroll.borderType = .bezelBorder
        let size = NSSize(width: 460, height: 340)
        scroll.frame = NSRect(origin: .zero, size: size)
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.font = .systemFont(ofSize: 12)
            textView.textColor = .labelColor
            textView.textContainerInset = NSSize(width: 6, height: 8)
            textView.isVerticallyResizable = true
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.frame = NSRect(x: 0, y: 0,
                                    width: size.width - NSScroller.scrollerWidth(for: .regular,
                                                                                 scrollerStyle: .legacy),
                                    height: size.height)
            textView.string = usageGuideText()
            textView.scrollToBeginningOfDocument(nil)
        }
        return scroll
    }
}
