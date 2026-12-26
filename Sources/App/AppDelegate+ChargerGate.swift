//  AppDelegate+ChargerGate.swift
//  BatKill
//
//  Charger restore gates (v0.2.8 CHANGE-093 / CHANGE-094):
//  - AC-807: hold auto-restore while the adapter cannot cover this Mac's
//    recommended minimum wattage, or while a restore drains the battery.
//  - AC-808: hold it too while the delivered power is not usable. Two distinct
//    states, each with its own honest copy, because they mean different things:
//      * `.chargerPowerPending`  — no reading, or <5W with the battery NOT
//        draining: telemetry is still warming up, so the copy only says it is
//        reading the charger power.
//      * `.chargerNotSupplying`  — <5W while the battery IS draining: the plug
//        is attached but the adapter delivers nothing, so the copy says so.
//    The reason follows the readings: it switches as soon as the state changes
//    (AC-808), never up front.
//
//  Extracted from `AppDelegate` (which sits on SwiftLint's 1000-line
//  file_length gate): the decisions stay short enough to read at a glance and
//  the copy lives next to the other gate messages.

import Foundation

extension AppDelegate {
    /// How long the "reading charger power" hold may last before releasing
    /// anyway (AC-808): 90s covers the ~30s telemetry warm-up after plugging
    /// in, yet still frees a dock that never reports input power. Only applies
    /// while the battery is NOT draining — a real drain keeps holding.
    static let chargerPowerPendingWaitLimit: TimeInterval = 90

    /// True when the connected adapter cannot even cover this Mac's
    /// recommended minimum wattage (AC-807 static check). Reads the adapter's
    /// negotiated rating (AdapterDetails.Watts) against the per-model table;
    /// either side unknown means "not insufficient" so an unreadable adapter
    /// or an unlisted model never holds the restore.
    var isChargerPowerInsufficient: Bool {
        chargerIsInsufficient(ratedWatts: powerLoadReader.chargerWatts(),
                              recommendedWatts: RecommendedCharger.currentMinimumWatts)
    }

    /// True when the delivered power is not usable yet (AC-808): no reading at
    /// all, or below 5W. This never claims the charger is too weak.
    var isChargerPowerUnconfirmed: Bool {
        chargerPowerUnconfirmed(inputWatts: powerLoadReader.currentPowerWatts())
    }

    /// True when the adapter is attached but delivering ~nothing while the
    /// battery IS draining (AC-808): the Mac is running off the battery, so
    /// "on AC" is not "powered". Verified against instantaneous current so the
    /// copy never accuses a healthy charger during telemetry warm-up.
    var isChargerNotSupplying: Bool {
        isChargerPowerUnconfirmed
            && batteryIsDraining(amperageMilliamps: powerLoadReader.batteryAmperageMilliamps())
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

    /// Holds auto-restore while the delivered power is unusable (AC-808)
    /// instead of restoring blind, and picks the copy that matches what the
    /// readings actually show — "reading the charger power" while nothing is
    /// measured yet, "charger not supplying power" once the battery is draining
    /// on an attached adapter. The reason is refreshed on every battery
    /// callback, so it changes only when the state changes.
    func holdAutoRestoreForUnusableChargerPower(context: LogContext) {
        processKiller.restoreGateState = .delayedLowBattery
        let notSupplying = isChargerNotSupplying
        processKiller.restoreGateReason = notSupplying ? .chargerNotSupplying : .chargerPowerPending
        chargerPowerPendingSince = notSupplying ? nil : Date()
        let reading = powerLoadReader.currentPowerWatts().map { String(format: "%.2fW", $0) } ?? "未读到"
        let amperage = powerLoadReader.batteryAmperageMilliamps()
            .map { String(format: "%.0fmA", $0) } ?? "未读到"
        if notSupplying {
            context.log("实际输入 \(reading)（<5W）、电池电流 \(amperage)（放电中），充电器未在供电，恢复暂缓")
            postSystemNotification(powerHintBody(loc("Charger not supplying power — check the cable",
                                                     "充电器未在供电，请检查充电线是否插稳")))
        } else {
            context.log("实际输入 \(reading)（<5W 或未读到）、电池电流 \(amperage)，功率未确认，恢复暂缓，待读到真实功率再继续")
            postSystemNotification(powerHintBody(loc("Reading charger power — restore on hold",
                                                     "正在读取充电器功率，恢复暂缓")))
        }
        powerActionInProgress = false
        syncLowBatteryGateTimer()
    }

    /// Keeps the hold's reason in step with the live readings (AC-808): while
    /// held, the reason flips between "reading" and "not supplying" as the
    /// battery current / input power change. No notification is re-sent — only
    /// the state and copy update.
    func updateChargerPowerHoldReason() {
        guard processKiller.restoreGateState == .delayedLowBattery,
              processKiller.restoreGateReason == .chargerPowerPending
                || processKiller.restoreGateReason == .chargerNotSupplying else {
            chargerPowerPendingSince = nil
            return
        }
        let notSupplying = isChargerNotSupplying
        let next: RestoreGateReason = notSupplying ? .chargerNotSupplying : .chargerPowerPending
        if processKiller.restoreGateReason != next {
            processKiller.restoreGateReason = next
            chargerPowerPendingSince = notSupplying ? nil : Date()
            logger("恢复门控原因更新: \(notSupplying ? "充电器未在供电" : "正在读取充电器功率")")
            return
        }
        if notSupplying {
            chargerPowerPendingSince = nil
        } else if chargerPowerPendingSince == nil {
            chargerPowerPendingSince = Date()
        }
    }

    /// True when the "reading charger power" wait has lasted long enough to
    /// stop trusting the telemetry (a dock that never reports must not block).
    var chargerPowerPendingWaitExpired: Bool {
        guard let since = chargerPowerPendingSince else { return false }
        return Date().timeIntervalSince(since) >= AppDelegate.chargerPowerPendingWaitLimit
    }

    /// Whether the held gate is one the 30s poll must watch: the low-battery
    /// gate and the charger gates all recover on their own once the condition
    /// clears, so each of them needs the poll.
    var chargerGateNeedsPoll: Bool {
        processKiller.restoreGateReason == .lowBattery
            || processKiller.restoreGateReason == .insufficientCharger
            || processKiller.restoreGateReason == .chargerPowerPending
            || processKiller.restoreGateReason == .chargerNotSupplying
    }

    /// Clears the charger gate after a short re-check (AC-808). The battery
    /// telemetry blips from 0 up to a few watts for a single sample while the
    /// adapter still delivers nothing (真机 22:18:53：一次 ≥5W 读数就让恢复在
    /// 「实际没供电」时放行), so the gate takes a second look 3s later and only
    /// then releases. Re-checking instead of counting polls keeps the normal
    /// plug-in path fast.
    func confirmChargerPowerThenRestore() {
        guard chargerPowerConfirmTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.chargerPowerConfirmTimer = nil
            let draining = batteryIsDraining(
                amperageMilliamps: self.powerLoadReader.batteryAmperageMilliamps())
            // 90s 上限只对「正在读取且未放电」生效：不上报功率的扩展坞不能永久
            // 拦住恢复；「未在供电」（在放电）没有上限，由用户处理。
            let waitExpired = self.chargerPowerPendingWaitExpired && !draining
            guard !self.batteryMonitor.isOnBattery,
                  !self.processKiller.isRestoring,
                  self.processKiller.restoreGateState == .delayedLowBattery,
                  !self.isChargerPowerInsufficient,
                  !draining,
                  !self.isChargerPowerUnconfirmed || waitExpired else {
                logger("充电器功率复检未通过（读数回落或仍在放电），继续暂缓恢复")
                return
            }
            self.processKiller.restoreGateState = .idle
            self.postSystemNotification(self.powerHintBody(
                loc("Charger power sufficient, restore started", "充电功率充足，开始恢复")))
            self.queuePowerAction(isOnBattery: false)
        }
        timer.tolerance = 0.5
        chargerPowerConfirmTimer = timer
    }

    /// True once the charger gate may clear: still on AC, nothing restoring,
    /// the gate is held for a charger reason, the battery stopped draining, the
    /// adapter covers the minimum again, and a usable power reading arrived
    /// (or the wait limit expired while nothing was draining).
    func shouldClearChargerPowerGate(declining: Bool) -> Bool {
        let heldForCharger = processKiller.restoreGateReason == .insufficientCharger
            || processKiller.restoreGateReason == .chargerPowerPending
            || processKiller.restoreGateReason == .chargerNotSupplying
        return !batteryMonitor.isOnBattery
            && !processKiller.isRestoring
            && processKiller.restoreGateState == .delayedLowBattery
            && heldForCharger
            && !declining
            && !isChargerPowerInsufficient
            && (!isChargerPowerUnconfirmed || chargerPowerPendingWaitExpired)
    }
}
