//  AppDelegate+ChargerGate.swift
//  BatKill
//
//  Charger-insufficient restore gate (v0.2.8 CHANGE-093, AC-807): auto-restore
//  is held while the connected adapter cannot cover this Mac's recommended
//  minimum wattage. Extracted from `AppDelegate` (which sits on SwiftLint's
//  1000-line file_length gate) — the decisions stay pure enough to read at a
//  glance, and the copy lives next to the other gate messages.

import Foundation

extension AppDelegate {
    /// True when the connected adapter cannot even cover this Mac's
    /// recommended minimum wattage (AC-807 static check). Reads the adapter's
    /// negotiated rating (`AdapterDetails.Watts`) against the per-model table;
    /// either side unknown means "not insufficient" so an unreadable adapter
    /// or an unlisted model never holds the restore.
    var isChargerPowerInsufficient: Bool {
        chargerIsInsufficient(ratedWatts: powerLoadReader.chargerWatts(),
                              recommendedWatts: RecommendedCharger.currentMinimumWatts)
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

    /// True once the charger-insufficient gate may clear: still on AC, nothing
    /// restoring, the gate is held for this reason, the battery stopped
    /// draining over the 10s window, and the adapter covers the minimum again.
    func shouldClearChargerPowerGate(declining: Bool) -> Bool {
        !batteryMonitor.isOnBattery
            && !processKiller.isRestoring
            && processKiller.restoreGateState == .delayedLowBattery
            && processKiller.restoreGateReason == .insufficientCharger
            && !declining
            && !isChargerPowerInsufficient
    }
}
