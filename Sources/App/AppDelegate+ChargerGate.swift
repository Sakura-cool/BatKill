//  AppDelegate+ChargerGate.swift
//  BatKill
//
//  Charger restore gates (v0.2.8 CHANGE-093 / CHANGE-094):
//  - AC-807: hold auto-restore while the adapter cannot cover this Mac's
//    recommended minimum wattage, or while a restore drains the battery.
//  - AC-808: hold it too while the charger reports ~0W input (telemetry is not
//    ready right after plugging in, or no power is flowing at all).
//
//  Extracted from `AppDelegate` (which sits on SwiftLint's 1000-line
//  file_length gate): the decisions stay short enough to read at a glance and
//  the copy lives next to the other gate messages.

import Foundation

extension AppDelegate {
    /// How long the charger gate may wait for real input power before the hold
    /// is released anyway (AC-808): 90s covers the ~30s telemetry warm-up after
    /// plugging in, yet still frees a dock that never reports input power.
    /// Time based, not poll-count based: a flapping power source can fire
    /// several battery callbacks within a second.
    static let chargerZeroWattWaitLimit: TimeInterval = 90

    /// True when the connected adapter cannot even cover this Mac's
    /// recommended minimum wattage (AC-807 static check). Reads the adapter's
    /// negotiated rating (AdapterDetails.Watts) against the per-model table;
    /// either side unknown means "not insufficient" so an unreadable adapter
    /// or an unlisted model never holds the restore.
    var isChargerPowerInsufficient: Bool {
        chargerIsInsufficient(ratedWatts: powerLoadReader.chargerWatts(),
                              recommendedWatts: RecommendedCharger.currentMinimumWatts)
    }

    /// True when the charger is not delivering power yet (AC-808): input power
    /// is ~0, which happens for up to ~30s after every plug-in.
    var isChargerNotDeliveringPower: Bool {
        chargerIsNotDelivering(inputWatts: powerLoadReader.currentPowerWatts())
    }

    /// Holds auto-restore because the charger is too weak (AC-807): the pending
    /// list is kept, the user is told to use a bigger charger, and the gate
    /// poll is armed so the restore resumes by itself once the adapter covers
    /// the minimum again and the battery stops draining.
    func holdAutoRestoreForChargerPower(context: LogContext) {
        processKiller.restoreGateState = .delayedLowBattery
        processKiller.restoreGateReason = .insufficientCharger
        chargerPowerNotified = true
        context.log("充电器功率不足（额定 < 本机推荐×90%），自动恢复延缓，待恢复列表保留")
        postSystemNotification(powerHintBody(loc("Charger power insufficient — use a higher power charger",
                                                 "充电器功率不足，请更换更大功率的充电器进行充电")))
        // No cooldown: the 30s gate poll resumes the restore on its own.
        powerActionInProgress = false
        syncLowBatteryGateTimer()
    }

    /// Holds auto-restore while the charger reports ~0W input (AC-808) instead
    /// of restoring blind. Bounded: the hold gives up after
    /// `chargerZeroWattWaitLimit`, so a dock that never reports input power
    /// cannot block restores forever.
    func holdAutoRestoreForChargerNotDelivering(context: LogContext) {
        processKiller.restoreGateState = .delayedLowBattery
        processKiller.restoreGateReason = .insufficientCharger
        chargerZeroWattSince = Date()
        context.log("实际输入 ≈0W（充电器未就绪或未供电），暂缓恢复，等待读到真实功率")
        postSystemNotification(powerHintBody(loc("Charger not delivering power yet — restore delayed",
                                                 "充电器尚未供电，恢复暂缓")))
        powerActionInProgress = false
        syncLowBatteryGateTimer()
    }

    /// Tracks how long the gate has been waiting for real charger input power
    /// (AC-808); the timestamp is dropped as soon as the gate is held for
    /// another reason or the charger reports power again.
    func updateChargerZeroWattWait() {
        guard processKiller.restoreGateState == .delayedLowBattery,
              processKiller.restoreGateReason == .insufficientCharger,
              isChargerNotDeliveringPower else {
            chargerZeroWattSince = nil
            return
        }
        if chargerZeroWattSince == nil { chargerZeroWattSince = Date() }
    }

    /// True when the ~0W wait has lasted long enough to stop trusting the
    /// reading (a dock that never reports input power must not block forever).
    var chargerZeroWattWaitExpired: Bool {
        guard let since = chargerZeroWattSince else { return false }
        return Date().timeIntervalSince(since) >= AppDelegate.chargerZeroWattWaitLimit
    }

    /// True once the charger gate may clear: still on AC, nothing restoring,
    /// the gate is held for this reason, the battery stopped draining, the
    /// adapter covers the minimum again, and the charger actually reports power
    /// (or the wait limit expired, so a silent dock cannot block forever).
    func shouldClearChargerPowerGate(declining: Bool) -> Bool {
        !batteryMonitor.isOnBattery
            && !processKiller.isRestoring
            && processKiller.restoreGateState == .delayedLowBattery
            && processKiller.restoreGateReason == .insufficientCharger
            && !declining
            && !isChargerPowerInsufficient
            && (!isChargerNotDeliveringPower || chargerZeroWattWaitExpired)
    }
}
