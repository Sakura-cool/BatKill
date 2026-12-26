//  UsageGuideText.swift
//  BatKill
//
//  Body of the in-app usage guide shown by the settings window's help button.
//  Extracted from `AppDelegate` (which hit SwiftLint's 1000-line file_length
//  gate) and kept alongside the other App-layer presentation helpers.
//
//  Mirrors docs/USAGE.md minus the installation section — the app is already
//  installed when this guide is reachable.

import AppKit

extension AppDelegate {
    /// Compact usage-guide body: battery saver, power contact issues, fan
    /// control, presets, and the temperature threshold guard.
    func usageGuideText() -> String {
        localizationManager.translate(
            "Battery saver:\n"
            + "1. Click the menu-bar battery icon → Settings\n"
            + "2. Tick apps to auto-stop on battery\n"
            + "3. Unplug → apps close after 30s; replug → they restore\n"
            + "\n"
            + "Power contact issues:\n"
            + "If power flips 3+ times within 10s, a standalone dialog asks you to "
            + "pause / ignore & continue / stop. On battery there is nothing to "
            + "continue, so only ignore or stop is offered. Unplug while it is open "
            + "and it collapses to a single OK after 5s.\n"
            + "BatKill never lists itself: suspending itself would freeze the very "
            + "code that must resume your apps.\n"
            + "Pending records that can never be restored (not an .app bundle and "
            + "absent from the app list) are cleared automatically with a log line "
            + "instead of pinning the badge; selections whose path was deleted from "
            + "disk are pruned on the next refresh. While auto-restore is held, the "
            + "popover explains why (e.g. battery below 20%, restore paused).\n"
            + "Auto-restore also waits for the charger: below 90% of this Mac's "
            + "recommended minimum, or while the battery still drains during a "
            + "restore, it stays paused until a bigger charger is plugged in. An unreadable "
            + "or below-5W reading waits for real power first: \"reading charger power\" "
            + "while the battery is not draining, \"charger not supplying power\" once it "
            + "is. Neither claims insufficient power, and the readout shows \"-\" "
            + "instead of 0.00W.\n\n"
            + "Charger power:\n"
            + "On AC, the popover shows delivered / rated watts after the plug icon "
            + "(e.g. 26.69W / 65W). Delivered watts keep 0.01W precision (two "
            + "decimals); the rated side is a nameplate value. It reads once when "
            + "the panel opens and then re-reads every second while the panel "
            + "stays open; nothing is read or shown on battery, and closing the "
            + "panel stops sampling at once. "
            + "Right after plugging in, a side that is not ready yet shows \"-\" "
            + "(e.g. - / 65W) — never 0W. A delivered value far below the rated "
            + "wattage while the battery still drains means the charger is too weak. "
            + "The same row also shows this Mac's recommended minimum "
            + "(e.g. Recommended ≥67W): the lowest wattage that keeps the Mac "
            + "running without draining the battery, matched to the model.\n\n"
            + "Fan control:\n"
            + "1. Open the temperature window\n"
            + "2. First use: tap Enable Fan Control, enter admin password once\n"
            + "3. Per fan pick Auto / Fixed / Curve\n"
            + "   - Auto: system-managed\n"
            + "   - Fixed: drag the slider (applies after 0.1s)\n"
            + "   - Curve: edit nodes on the chart (applies after 0.1s)\n"
            + "4. Status badge next to the picker shows Applied/Applying\n\n"
            + "Presets:\n"
            + "Save the current layout, apply or delete saved presets.\n\n"
            + "Threshold guard:\n"
            + "Set 60-120°C; above it fans return to system control.",
            "电池省电：\n"
            + "1. 点菜单栏电池图标 → 设置\n"
            + "2. 勾选电池供电时自动停止的软件\n"
            + "3. 拔电源 → 30 秒后自动关闭；插回 → 自动恢复\n"
            + "\n"
            + "电源接触不良：\n"
            + "10 秒内电源翻转 ≥3 次会弹出独立对话框，让你选择\n"
            + "「暂停恢复 / 继续忽略异常，继续恢复 / 停止」；电池供电时不提供\n"
            + "「继续恢复」（恢复只发生在接电）。弹窗期间拔电持续 5 秒后\n"
            + "收敛为单一「知道了」。\n"
            + "列表中不含 BatKill 自身：挂起自身会冻结负责恢复的程序本身。\n"
            + "待恢复列表里无法恢复的记录（既不是 .app，也不在应用列表）会自动清除并记日志，不再卡住徽标；\n"
            + "磁盘上已删除的旧勾选会在列表刷新时自动修剪。\n"
            + "自动恢复被暂停时，弹出窗口说明句会写明原因（如「因电量低于 20%，n 个应用暂停恢复」）。\n"
            + "充电器功率不足时同样不自动恢复：额定低于本机推荐最小功率的 90%，或恢复中接电电量仍在下降，\n"
            + "都会暂停并提示换更大功率的充电器，换好或电量止跌后自动继续。\n"
            + "读不到功率、或读到 <5W 但电池没在放电（遥测未就绪）时，会先等真实功率再恢复，\n"
            + "提示「正在读取充电器功率」；插着适配器却在放电（实际没供电）则提示「充电器未在供电」，\n"
            + "并提示检查充电线。两者都不说成功率不足，功率显示为「-」而不是 0.00W。\n\n"
            + "充电器功率：\n"
            + "接电时，弹出窗口插头图标后显示「实际输入 / 额定」瓦数（如 26.69W / 65W），\n"
            + "实际输入保留两位小数（精度 0.01W），额定为标称值；\n"
            + "打开面板即读一次，之后面板打开期间每秒刷新一次；关闭面板立即停止读取，电池供电时不显示。\n"
            + "刚插上电源时未就绪的一侧显示「-」（如 - / 65W），不会显示 0W。\n"
            + "实际输入明显低于额定且电量仍在下降，说明充电器功率不足。\n"
            + "同一行右侧还显示本机「推荐 ≥67W」：让这台 Mac 正常使用且电池不放电所需的最低功率（按机型自动匹配）。\n\n"
            + "风扇控制：\n"
            + "1. 打开温度窗口\n"
            + "2. 首次使用：点「启用风扇控制」并输入一次管理员密码\n"
            + "3. 每把风扇可选 自动 / 定速 / 调速\n"
            + "   - 自动：交还系统控制\n"
            + "   - 定速：拖动滑块（0.1 秒后生效）\n"
            + "   - 调速：编辑曲线节点（0.1 秒后生效）\n"
            + "4. 模式行状态徽标显示「已生效/生效中」\n\n"
            + "预设：\n"
            + "保存当前布局，一键应用或删除预设。\n\n"
            + "温度阈值保护：\n"
            + "设置 60-120°C，超过后风扇自动交还系统。"
        )
    }
}
