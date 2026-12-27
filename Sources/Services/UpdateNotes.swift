//
//  UpdateNotes.swift
//  BatKill
//
//  Built-in bilingual "what's new" notes shown by the update overview window
//  (v0.2.9, AC-901~905). The copy authority is
//  `versions/v0.2.9/product/update-notes-matrix.md` — entries here must match
//  that table verbatim (update the matrix first, then this file). Versions not
//  listed fall back to the GitHub release body, then to a generic line.
//

import Foundation

/// One language's notes for a version, split into the three fixed groups.
/// An empty group is not rendered (design-spec §2).
struct UpdateNoteSections {
    let added: [String]
    let improved: [String]
    let fixed: [String]
}

/// Bilingual notes for one version.
struct LocalizedUpdateNotes {
    let zh: UpdateNoteSections
    let en: UpdateNoteSections
}

enum UpdateNotes {

    // MARK: - Built-in table (authority: update-notes-matrix.md)

    static let table: [String: LocalizedUpdateNotes] = [
        "0.2.9": LocalizedUpdateNotes(
            zh: UpdateNoteSections(
                added: [
                    "更新概览窗口：更新后首次启动展示本次更新内容；发现新版本时展示更新内容预览",
                    "发现新版本自动提醒，每个版本只提醒一次，不再反复打扰"
                ],
                improved: [
                    "手动检查更新发现新版时，先展示更新内容，由你确认后再下载"
                ],
                fixed: [
                    "应用内说明书内容较多时被裁切、无法滚动",
                    "更新概览窗口内容较高时被压扁、正文溢出窗口外",
                    "关闭更新概览窗口后同一版本仍可能再次弹出",
                    "Intel Mac 上 CPU 温度显示为 0，风扇曲线与超温保护失效"
                ]
            ),
            en: UpdateNoteSections(
                added: [
                    "Update overview window: see what's new after updating, and preview release notes when a new version is found",
                    "Automatic new-version notice, shown only once per version"
                ],
                improved: [
                    "Manual update check now shows release notes first — you decide before downloading"
                ],
                fixed: [
                    "In-app usage guide was clipped with no scrollbar — it now scrolls",
                    "The overview window could be squashed with text overflowing — its height now follows the content",
                    "Closing the overview window could still re-show the same version",
                    "CPU temperature read 0 on Intel Macs, disabling fan curves and over-heat protection"
                ]
            )
        ),
        "0.2.8": LocalizedUpdateNotes(
            zh: UpdateNoteSections(
                added: [
                    "弹出窗口显示本机推荐充电功率（如「推荐 ≥67W」）",
                    "多充电器支持：实时输入按总和、判定按总功率、额定展示最强适配器"
                ],
                improved: [
                    "自动恢复被拦住时说明真实原因（电量 / 功率不足 / 接触不良 / 未在供电等 8 档）",
                    "充电器功率不足分级处理：电量 <20% 才挂起选中程序，≥20% 仅提示"
                ],
                fixed: [
                    "待恢复列表中的幽灵记录导致恢复永久失效、徽标卡住",
                    "待恢复徽标与计数不同步",
                    "弹窗打开后内容变化时窗口不跟随调整、内容被裁切"
                ]
            ),
            en: UpdateNoteSections(
                added: [
                    "Recommended charger wattage in the popover (e.g. \"≥67W\")",
                    "Multi-charger support: summed input, total-power decisions, strongest adapter shown"
                ],
                improved: [
                    "Restore holds now explain the real reason (8 states: battery, weak charger, contact issue, not supplying…)",
                    "Weak-charger handling is battery-aware: suspend only below 20%, hint-only otherwise"
                ],
                fixed: [
                    "Ghost pending-restore entries blocked restores forever and stuck the badge",
                    "Pending-restore badge fell out of sync with the real count",
                    "Popover window didn't resize with its content and clipped new lines"
                ]
            )
        )
    ]

    // MARK: - Lookup

    /// Normalizes a version string by stripping a leading "v" ("v0.2.9" → "0.2.9").
    static func normalize(_ version: String) -> String {
        version.hasPrefix("v") ? String(version.dropFirst()) : version
    }

    /// Built-in notes for a version, or nil when the version is not listed
    /// (callers then fall back to the release body, then the generic line).
    static func notes(forVersion version: String) -> LocalizedUpdateNotes? {
        table[normalize(version)]
    }

    // MARK: - Presentation gating (pure, unit-tested)

    /// Scenario A (AC-901): show the post-update overview when this version
    /// was never shown before — either no record at all, or the current
    /// version is newer than the last shown one. A downgrade or the same
    /// version does not re-show.
    static func shouldShowPostUpdate(current: String, lastShown: String?) -> Bool {
        guard let lastShown, !lastShown.isEmpty else { return true }
        return compareVersions(normalize(lastShown), normalize(current))
    }

    /// Scenario B (AC-902): notify only when the remote version is newer than
    /// the installed one AND that exact remote version was not notified
    /// before. `lastNotified == nil` means nothing was ever notified.
    static func shouldNotifyUpdate(remote: String, current: String, lastNotified: String?) -> Bool {
        let r = normalize(remote)
        guard compareVersions(normalize(current), r) else { return false }
        guard let lastNotified, !lastNotified.isEmpty else { return true }
        return normalize(lastNotified) != r
    }

    // MARK: - Generic fallback (update-notes-matrix.md 文末)

    /// Shown when neither built-in notes nor a release body is available.
    static let genericFallbackZh = "本次更新包含功能改进与问题修复。"
    static let genericFallbackEn = "This update includes feature improvements and bug fixes."
}
