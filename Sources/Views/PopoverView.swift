//  PopoverView.swift
//  BatKill
//
//  The compact popover panel shown when the user left-clicks the menu-bar
//  icon. Displays the current power status, a badge count, and a quick
//  action -- "Kill Now" on battery, or a subdivided restore entry
//  ("Restore Sequentially" + "Bulk Quick Restore") when apps are pending.
//
//  This is NOT the full settings window -- it is a lightweight status
//  dashboard. The full settings panel is hosted by SettingsView in a
//  separate NSWindow.
//
//  Architecture:
//    - Hosted inside an NSPanel (popover) by MenuBarManager
//    - Receives BatteryMonitor, AppLister, ProcessKiller, and
//      LocalizationManager as ObservedObjects (not EnvironmentObjects)
//    - Full settings panel is opened via right-click → "Show Window"

import AppKit
import SwiftUI

// MARK: - Popover Content (shown from menu bar)

/// Compact status popover displayed on left-click of the menu-bar icon.
/// Shows power state, badge count, and a quick action -- "Kill Now" on
/// battery, or a subdivided restore entry ("Restore Sequentially" +
/// "Bulk Quick Restore") when apps are pending.
struct PopoverView: View {

    // MARK: - Observed Objects

    /// Monitors battery/AC state and battery percentage.
    @ObservedObject var batteryMonitor: BatteryMonitor

    /// Provides the list of installed apps and their selection state.
    @ObservedObject var appLister: AppLister

    /// Manages kill/restore operations and pending restore count.
    @ObservedObject var processKiller: ProcessKiller

    /// Provides translations and the current language selection.
    @ObservedObject var lm: LocalizationManager

    /// Samples the charger power profile for the AC icon row (v0.2.7
    /// CHANGE-085). Driven by this view's lifetime: sampled on appear, one
    /// refresh 5s later, stopped on disappear / switch to battery.
    @ObservedObject var chargerPower: ChargerPowerProbe

    // MARK: - Body

    var body: some View {
        VStack(spacing: 12) {
            // ── Power Status Bar ──
            // Colored dot + battery percentage or "AC Power", with the
            // power-source icon trailing the text and the badge on the right
            HStack(spacing: 6) {
                Circle()
                    .fill(batteryMonitor.isOnBattery ? Color.red : Color.green)
                    .frame(width: 8, height: 8)
                Text(powerText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: batteryMonitor.isOnBattery ? "battery.25" : "powerplug.fill")
                    .font(.caption)
                    .foregroundColor(batteryMonitor.isOnBattery ? .red : .green)
                    .accessibilityLabel(batteryMonitor.isOnBattery ? lm.translate("Battery", "电池") : lm.translate("AC Power", "交流电"))
                // ── Charger Power (AC only) ──
                // Delivered / rated wattage trailing the AC icon (v0.2.7
                // CHANGE-085). Sampled only while this panel is open on AC,
                // re-reading every 1s (CHANGE-087); never rendered or sampled
                // on battery (AC-703). Unsampled values show "-" rather than
                // 0W (AC-704, CHANGE-086).
                if let chargerPowerText {
                    Text(chargerPowerText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .layoutPriority(1)
                        .accessibilityLabel(lm.translate(
                            "Charger power \(chargerPowerText)",
                            "充电功率 \(chargerPowerText)"
                        ))
                        .help(lm.translate(
                            "Charger power (delivered / rated)",
                            "充电功率（实际输入 / 充电器额定）"
                        ))
                }
                Spacer(minLength: 4)
                // ── Recommended charger wattage (AC only) ──
                // Same row as the delivered/rated pair, right-aligned next to
                // the badge (v0.2.8 CHANGE-091, AC-805). Hidden when the model
                // is not in the table, so unknown Macs show nothing.
                if let recommendedChargerText {
                    Text(recommendedChargerText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityLabel(recommendedChargerText)
                        .help(lm.translate(
                            "Lowest charger wattage that keeps this Mac running without draining the battery",
                            "最低推荐充电功率：本机正常使用且电池不处于放电状态所需的最低功率"
                        ))
                }
                badgeView
            }

            // ── Badge Explanation ──
            // Contextual text explaining what the badge number means. When the
            // automatic restore is gated the icon turns into an orange warning
            // and the copy names the reason (v0.2.8 AC-806).
            // Hidden when nothing is pending: with an empty badge the copy would
            // read "0 个应用恢复暂缓" (impl-audit A2, CHANGE-106) — a gate that
            // holds nothing has nothing to explain, and the corner notification
            // already reported the charger state.
            if badgeCount > 0 {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Image(systemName: explanationIcon)
                            .foregroundColor(explanationIconTint)
                            .font(.caption)
                        Text(explanationText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    // AC-808: the waiting states name what they wait for; the
                    // read-failure state says a usable reading is awaited (a 5s
                    // poll re-judges it, no replug needed).
                    if let hint = gateNextStepText {
                        Text(hint)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .padding(.leading, 16)
                    }
                    // CHANGE-105: the charger is too weak but the battery is
                    // fine, so the restore still runs (only slower). The
                    // insufficiency is displayed regardless of the battery
                    // level; it must not claim a hold here, hence the neutral
                    // "takes longer" wording.
                    if let advisory = weakChargerAdvisoryText {
                        Text(advisory)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .padding(.leading, 16)
                    }
                }
            }

            // ── Quick Action ──
            // On battery: a single "Kill Now" button. On AC with pending apps:
            // two restore actions -- "Restore Sequentially" (primary, filled
            // green) and "Bulk Quick Restore" (secondary, outlined green) --
            // subdividing the former single "Restore Now" button so the
            // status-bar popover matches the settings window's dual restore
            // entry (design-spec §1.2). Disabled while a kill/restore is in
            // flight to prevent rapid double-clicks.
            if shouldRestore {
                VStack(spacing: 6) {
                    // Sequential restore -- safe default (primary, filled green).
                    Button {
                        processKiller.restoreSequential(using: appLister.apps) { appLister.refreshAppList() }
                    } label: {
                        Label(lm.translate("Restore Sequentially", "依次恢复"),
                              systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(quickActionDisabled ? 0.45 : 1.0))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(quickActionDisabled)
                    .help(lm.translate(
                        "Restore pending apps one at a time",
                        "依次恢复待恢复软件（逐个有序）"
                    ))

                    // Bulk quick restore -- secondary, outlined green; requires
                    // confirmation because launching many apps may stutter.
                    Button { confirmBulkRestore() } label: {
                        Label(lm.translate("Bulk Quick Restore", "批量快速恢复"),
                              systemImage: "arrow.clockwise")
                            .font(.caption)
                            .foregroundColor(Color.green.opacity(quickActionDisabled ? 0.45 : 1.0))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.green.opacity(quickActionDisabled ? 0.45 : 1.0), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(quickActionDisabled)
                    .help(lm.translate(
                        "Restore all pending apps at once (may stutter)",
                        "一次性恢复全部待恢复软件（可能造成卡顿）"
                    ))
                }
            } else {
                // Kill Now -- terminates selected running apps (red, filled).
                Button {
                    processKiller.killSelected(appLister.apps) { appLister.refreshAppList() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .frame(width: 14, alignment: .center)
                        Text(lm.translate("Kill Now", "立即停止"))
                    }
                    .font(.caption)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(quickActionDisabled ? 0.45 : 1.0))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(quickActionDisabled)
            }

            // ── Status Info / Restore Progress ──
            // When a restore is in flight, the static app summary gives way
            // to a compact linear progress bar so the narrow popover surfaces
            // live restore progress (design-spec §2.2). Reads ProcessKiller's
            // @Published progress fields only -- no business-logic calls here.
            // The bar vanishes with `isRestoring` when the run completes.
            if processKiller.isRestoring {
                restoreProgressBar
            } else {
                // Total app count and running count summary
                Text(statusInfo)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding()
        .frame(width: 260)
        .onAppear { startChargerPowerIfNeeded() }
        .onDisappear { chargerPower.stop() }
        // Switching power source while the popover is open: stop on battery,
        // restart the sample cycle when AC returns (AC-703).
        .onChange(of: batteryMonitor.isOnBattery) { _, isOnBattery in
            if isOnBattery {
                chargerPower.stop()
            } else {
                chargerPower.start()
            }
        }
    }

    // MARK: - Badge View

    /// Capsule-shaped badge in the top-right corner showing the pending
    /// restore count (matches the menu-bar icon badge and the pending list).
    /// Always occupies its slot (hidden via opacity at 0) so the popover
    /// layout never jumps when the count changes.
    private var badgeView: some View {
        Text("\(badgeCount)")
            .font(.caption).fontWeight(.semibold)
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.green)
            .clipShape(Capsule())
            .opacity(badgeCount > 0 ? 1 : 0)
    }

    // MARK: - Quick Action State

    /// Whether the quick-action button should restore pending apps (true)
    /// or kill selected running apps (false).
    private var shouldRestore: Bool {
        processKiller.pendingRestoreCount > 0
    }

    /// Whether the quick-action button should be disabled: while a
    /// kill/restore is in flight (debounce), or when there is no
    /// actionable target for the current mode.
    private var quickActionDisabled: Bool {
        if processKiller.isKilling || processKiller.isRestoring { return true }
        if shouldRestore { return false }
        return !appLister.apps.contains(where: { $0.isSelected && $0.isRunning })
    }

    /// Presents the bulk-restore confirmation and, on confirm, restores all
    /// pending apps at once (AC-605 "may stutter" warning). Uses NSAlert
    /// rather than SwiftUI `.alert` because the popover is hosted in a
    /// non-activating NSPanel, where a SwiftUI alert may not reliably
    /// present; NSAlert is the design's established fallback for non-window
    /// contexts (design-spec §6.2).
    private func confirmBulkRestore() {
        let alert = NSAlert()
        alert.messageText = lm.translate(
            "Bulk restore may cause temporary stutter",
            "批量恢复可能造成短暂卡顿"
        )
        alert.informativeText = lm.translate(
            "Restore all pending apps now?",
            "确定立即恢复全部待恢复软件？"
        )
        alert.addButton(withTitle: lm.translate("Restore", "恢复"))
        alert.addButton(withTitle: lm.translate("Cancel", "取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            processKiller.restoreKilledApps(using: appLister.apps) { appLister.refreshAppList() }
        }
    }

    // MARK: - Computed Values

    /// Pending restore count — the badge always reflects "how many apps are
    /// still pending restore", independent of power state (matches the
    /// menu-bar icon badge and the pending list).
    private var badgeCount: Int {
        processKiller.pendingRestoreCount
    }

    /// Localized power source text with battery percentage.
    private var powerText: String {
        if batteryMonitor.isOnBattery {
            return lm.translate("Battery — \(Int(batteryMonitor.batteryPercentage))%", "电池 — \(Int(batteryMonitor.batteryPercentage))%")
        }
        return lm.translate("AC Power", "交流电")
    }

    /// Charger power text ("52.9W / 65W") — AC only (AC-701/AC-703). On AC it
    /// is always rendered; values IOKit has not reported yet show as "-"
    /// placeholders instead of "0W" (AC-704, CHANGE-086).
    private var chargerPowerText: String? {
        guard !batteryMonitor.isOnBattery else { return nil }
        return ChargerPowerFormat.text(for: chargerPower.reading ?? ChargerPowerReading.unknown)
    }

    /// Starts the charger power sample cycle when the popover appears on AC
    /// power. On battery the capability is inactive (AC-703): no sampling.
    /// The cycle keeps re-sampling every 1s (CHANGE-087) until `stop()`, which
    /// `onDisappear` and `MenuBarManager.onPopoverClose` both call.
    private func startChargerPowerIfNeeded() {
        guard !batteryMonitor.isOnBattery else { return }
        chargerPower.start()
    }

    /// Explains what the badge count means in the current power context.
    /// The badge always shows `pendingRestoreCount` (待恢复数, per the badge
    /// semantic fix), so both branches describe the pending-restore set — on
    /// battery those apps are stopped awaiting AC, on AC they will restore.
    /// While the gate holds the automatic restore, the copy names the reason
    /// instead of promising a restore that will not happen (v0.2.8 AC-806).
    private var explanationText: String {
        if isRestoreGated {
            return gatePausedExplanation(reason: processKiller.restoreGateReason,
                                         count: badgeCount) { lm.translate($0, $1) }
        }
        if batteryMonitor.isOnBattery {
            return lm.translate(
                "\(badgeCount) app(s) waiting to restore on AC",
                "\(badgeCount) 个应用等待接电恢复"
            )
        } else {
            return lm.translate(
                "\(badgeCount) app(s) will restore on AC",
                "\(badgeCount) 个应用将在接电时恢复"
            )
        }
    }

    /// True while the automatic restore is held by the low-battery / paused
    /// gate; manual restore entries stay enabled (AC-601/AC-608).
    private var isRestoreGated: Bool {
        if case .delayedLowBattery = processKiller.restoreGateState { return true }
        return false
    }

    /// Leading icon for the explanation line: a warning triangle while gated,
    /// otherwise the original battery / AC restore glyph.
    /// Second caption line: what the hold is waiting for (AC-808).
    private var gateNextStepText: String? {
        guard isRestoreGated else { return nil }
        return gatePausedNextStep(reason: processKiller.restoreGateReason) { lm.translate($0, $1) }
    }

    /// Second caption line when the charger is weaker than this Mac wants but
    /// the battery is fine (v0.2.8 CHANGE-105): the restore still runs, just
    /// slower, so the copy must not claim a hold. Judged on the chargers' total
    /// power via `chargerIsInsufficient`, which looks at power only — the
    /// battery level decides the wording, never whether it is displayed.
    private var weakChargerAdvisoryText: String? {
        let visible = chargerInsufficiencyHintVisible(
            totalWatts: chargerPower.totalWatts,
            recommendedWatts: RecommendedCharger.currentMinimumWatts,
            onAC: !batteryMonitor.isOnBattery,
            gated: isRestoreGated,
            pendingCount: badgeCount
        )
        guard visible else { return nil }
        return lm.translate("Low charger power — restore time extended",
                            "充电器功率较小，恢复时间将延长")
    }

    private var explanationIcon: String {
        // "Reading charger power" is a wait, not a fault: keep the neutral AC
        // glyph instead of the orange warning triangle. "Charger not
        // supplying power" is a real fault, so it keeps the triangle (AC-808).
        if isRestoreGated {
            let waiting = processKiller.restoreGateReason == .chargerPowerPending
                || processKiller.restoreGateReason == .chargerPowerUnread
            return waiting ? "bolt.slash" : "exclamationmark.triangle.fill"
        }
        return batteryMonitor.isOnBattery ? "arrow.triangle.2.circlepath" : "bolt.slash"
    }

    /// Icon colour for the explanation line. The waiting states are a wait, not
    /// a fault, so they stay neutral grey even while the gate is up — matching
    /// the neutral bolt.slash the copy matrix lists for them (AC-806 例外).
    private var explanationIconTint: Color {
        guard isRestoreGated else { return .secondary }
        let waiting = processKiller.restoreGateReason == .chargerPowerPending
            || processKiller.restoreGateReason == .chargerPowerUnread
        return waiting ? .secondary : .orange
    }

    /// Right-aligned "推荐 ≥67W" line (v0.2.8 AC-805): this Mac's lowest
    /// recommended charger wattage. AC only -- the value is meaningful next to
    /// the charger in use -- and hidden when the model is not in the table.
    private var recommendedChargerText: String? {
        guard !batteryMonitor.isOnBattery, let label = RecommendedCharger.currentLabel else { return nil }
        return lm.translate("\(label)", "推荐 \(label)")
    }

    /// Summary line showing total app count and how many are running.
    private var statusInfo: String {
        let total = appLister.apps.count
        let running = appLister.apps.filter(\.isRunning).count
        return lm.translate("\(total) apps · \(running) running", "共 \(total) 个 · \(running) 运行中")
    }

    // MARK: - Restore Progress (compact popover variant)

    /// Compact linear restore progress bar tailored to the 260pt popover: a
    /// slim ProgressView plus a single-line caption. Reads ProcessKiller's
    /// published progress directly (the same source as the shared
    /// RestoreProgressRow in SettingsView) but keeps the caption to one line
    /// -- the wait-interval segment is dropped -- so it never wraps in the
    /// narrow panel.
    private var restoreProgressBar: some View {
        VStack(alignment: .leading, spacing: 3) {
            ProgressView(
                value: Double(processKiller.restoreDone),
                total: Double(max(processKiller.restoreTotal, 1))
            )
            .progressViewStyle(.linear)
            .controlSize(.small)
            .tint(.green)

            Text(restoreProgressCaption)
                .font(.caption2)
                .foregroundColor(.secondary)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Single-line progress caption reusing the shared translation keys
    /// ("Restored %d / %d", "Restoring %@…", "Next: %@") so wording matches
    /// SettingsView / PendingRestoreSheet. The wait-interval segment is
    /// intentionally omitted to keep the line within 260pt.
    private var restoreProgressCaption: String {
        let restored = lm.translate(
            "Restored %d / %d",
            "已恢复 %d / %d",
            processKiller.restoreDone,
            processKiller.restoreTotal
        )
        switch processKiller.restorePhase {
        case .waiting:
            let name = processKiller.nextRestoreName ?? "—"
            let next = lm.translate("Next: %@", "下一个：%@", name)
            return "\(restored) · \(next)"
        case .restoring(let name):
            let restoring = lm.translate("Restoring %@…", "正在恢复 %@…", name)
            return "\(restored) · \(restoring)"
        case .idle:
            return restored
        }
    }
}
