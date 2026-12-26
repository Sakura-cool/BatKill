//  AppDelegate+ChargerGate.swift
//  BatKill
//
//  Charger restore gates (v0.2.8 CHANGE-093 / CHANGE-094):
//  - AC-807: while the battery is also below 20%, hold auto-restore when the
//    adapter is far below this Mac's recommended minimum wattage (< 50%), or
//    while a restore itself drains the battery. From 20% up the restore runs
//    anyway (用户口径 2026-12-26): a weak charger only makes it slower.
//  - AC-808: hold it too while the charger is not usable, in three states that
//    mean different things. All three are judged on the **handshake power**
//    (`AdapterDetails.Watts`) plus the battery current — never on the live
//    `SystemPowerIn`, which reads 0.00W for long stretches even when the
//    adapter is fine (真机 2026-12-26 23:51~23:56，握手 65W / 实时 0.00W):
//      * `.chargerPowerUnread`     — no handshake yet: the copy says the charger
//        power has not been read and waits for a reading.
//      * `.chargerPowerPending`    — handshake <5W and the battery is not
//        draining: the copy says it is reading, and waits for the current.
//      * `.chargerNotSupplying`    — the battery IS draining, whatever the
//        handshake says: the plug is attached but the Mac runs off the battery.
//    None of these expires on a timer (用户口径 2026-12-26): the verdict waits
//    for the readings instead of guessing. The reason follows the readings —
//    it switches only when the state changes, never up front.
//
//  Extracted from `AppDelegate` (which sits on SwiftLint's 1000-line
//  file_length gate): the decisions stay short enough to read at a glance and
//  the copy lives next to the other gate messages.

import Foundation

extension AppDelegate {
    /// How long an unusable reading may stay unresolved before it is judged a
    /// failure (AC-808). Expiry does NOT release the gate — releasing would
    /// restore apps while the Mac may still be running off the battery; it
    /// stops the polling and waits for the charger to be plugged in again.
    static let chargerPowerReadTimeout: TimeInterval = 90

    /// True when the connected adapter is far below this Mac's recommended
    /// minimum wattage (AC-807 static check): half of it. Either side unknown
    /// means "not insufficient", so an unreadable adapter or an unlisted model
    /// never holds the restore.
    var isChargerPowerInsufficient: Bool {
        chargerIsInsufficient(ratedWatts: powerLoadReader.totalInputWatts(),
                              recommendedWatts: RecommendedCharger.currentMinimumWatts)
    }

    /// Whether the insufficient-charger gate applies at all: total charger
    /// power below 推荐×50% **and** battery below 20% (AC-807, reaffirmed by
    /// CHANGE-103). 用户口径 2026-12-27 的分工：功率不足是**显示文本**的判定，
    /// 动作（挂起选中程序）在这之上再加电量条件 —— 电量 ≥20% 时什么都不做，
    /// 弱充电器照常依次恢复。
    var isChargerInsufficiencyHoldActive: Bool {
        isChargerPowerInsufficient && batteryMonitor.batteryPercentage < 20
    }

    /// The hold reason for the current charger, or nil when the restore may go
    /// ahead (AC-808). Judged on the **handshake power** (`AdapterDetails.Watts`),
    /// not the live `SystemPowerIn`: 真机 2026-12-26 23:51~23:56 握手一直 65W，
    /// 实时输入却整段读 0.00W，用实时功率判会把恢复永久拦住（用户口径）。
    var chargerPowerHoldReason: RestoreGateReason? {
        chargerHoldReason(inputWatts: chargerPowerEvidenceSummary().watts,
                          amperageMilliamps: powerLoadReader.batteryAmperageMilliamps())
    }

    /// Power evidence for the gate plus its log label (CHANGE-100): the adapter
    /// handshake when readable, else the delivering port's negotiated power.
    /// `watts` is what the gate judges; `text` says where the number came
    /// from so a log reader can tell 握手功率 from 端口协商功率.
    func chargerPowerEvidenceSummary() -> (text: String, watts: Double?) {
        let total = powerLoadReader.totalInputWatts()
        let portWatts = chargerPortWatts()
        guard let watts = chargerPowerEvidence(totalWatts: total, portWatts: portWatts) else {
            return ("功率未读到", nil)
        }
        let source: String
        if total != nil {
            source = ChargerAdapterSelector.isMultiCharger(count: powerLoadReader.chargerCount())
                ? String(format: "汇总功率 %.0fW", watts)
                : String(format: "握手功率 %.0fW", watts)
        } else {
            source = String(format: "端口协商功率 %.0fW", watts)
        }
        return (source, watts)
    }

    /// Extra gate-log context when several chargers are plugged in
    /// (CHANGE-102): how many adapters there are and the handshake the popover
    /// shows (the one contributing the most power). Empty for a single charger.
    func chargerAdapterLogText() -> String {
        let count = powerLoadReader.chargerCount() ?? 1
        guard ChargerAdapterSelector.isMultiCharger(count: count) else { return "" }
        let best = powerLoadReader.chargerWatts().map { String(format: "%.0fW", $0) } ?? "未读到"
        return "（\(count) 个适配器，展示用最佳握手 \(best)）"
    }

    /// Negotiated power of the delivering port (second evidence source,
    /// CHANGE-100); nil when no port reports one.
    func chargerPortWatts() -> Double? {
        ChargerPortReader().activePort()?.maxPowerWatts
    }

    /// True when the delivered power is not usable yet (AC-808): no reading at
    /// all, or below 5W. This never claims the charger is too weak.
    var isChargerPowerUnconfirmed: Bool {
        chargerPowerHoldReason != nil
    }

    /// Handles a battery-percentage change: low-battery gating (AC-601/602),
    /// decline warnings (AC-615~617), manual-override suppression (AC-618),
    /// and the charger gates (AC-807/808).
    func handleBatteryPercentageChange(_ pct: Double) {
        let now = Date()
        batterySnapshots.append((now, pct))
        batterySnapshots = batterySnapshots.filter { $0.time >= now.addingTimeInterval(-10) }

        // Manual restore running: ignore auto pause/gating (AC-618).
        guard !processKiller.manualRestoreOverride else { return }

        // Contact issue pending: hold all auto gate/restore decisions until the
        // user resolves the dialog (AC-614).
        guard !contactIssue else { return }

        // Restore context: a restore in progress / just completed. An interrupt
        // during restore pauses (AC-617, `.paused`); an initial low-battery drop
        // on AC is a plain low-battery gate (`.lowBattery`, auto-resumes at >=20%).
        let restoreContext = processKiller.isRestoring
            || processKiller.restoreGateState == .restoring
            || processKiller.restoreGateState == .completed

        // AC-617: below 20% while restoring on AC -> pause auto-restore.
        if shouldDelayAutoRestore(batteryPercentage: pct) {
            holdForLowBattery(restoreContext: restoreContext)
            return
        }

        // AC-615/616: decline / rapid-decline over the sliding window. Only
        // meaningful while on AC (weak charger / high consumption during the
        // restore); on battery, natural drain is the expected state.
        let deltaStatus = analyzeBatteryDelta(
            snapshots: batterySnapshots, now: now,
            onAC: !batteryMonitor.isOnBattery)
        handleDeclineWarnings(pct: pct, status: deltaStatus, restoreContext: restoreContext)

        resumeLowBatteryGateIfNeeded(pct: pct)

        // AC-807/808: the charger gate clears once the adapter covers the
        // minimum again, reports real input power, and the battery stopped
        // draining. The hold's copy is refreshed first so it tracks the
        // readings instead of freezing on the state seen at plug-in time.
        updateChargerPowerHoldReason()
        if shouldClearChargerPowerGate(declining: deltaStatus.declining) {
            // 3s 复检后才放行：读数会在 0 与几瓦之间抖动（AC-808 真机）。
            confirmChargerPowerThenRestore()
        }
        syncLowBatteryGateTimer()
    }

    /// AC-617 / AC-807: below 20% on AC holds the restore; a weak charger is
    /// the more actionable cause, so it wins the copy. (CHANGE-103: the weak
    /// charger alone now suspends the apps instead of holding the restore.)
    private func holdForLowBattery(restoreContext: Bool) {
        defer { rapidDeclineNotified = false }
        guard !batteryMonitor.isOnBattery,
              processKiller.restoreGateState != .delayedLowBattery else { return }
        processKiller.restoreGateState = .delayedLowBattery
        if isChargerPowerInsufficient {
            holdAutoRestoreForChargerPower(context: LogContext(name: "batteryChange"))
        } else {
            processKiller.restoreGateReason = restoreContext ? .paused : .lowBattery
            postSystemNotification(loc("Battery low, auto-restore paused", "电量不足，自动恢复已暂停"))
        }
    }

    /// AC-615~619: decline warnings on AC (restore-context pause, rapid
    /// decline, weak-charger hint).
    private func handleDeclineWarnings(pct: Double, status: BatteryDeltaStatus,
                                       restoreContext: Bool) {
        guard status.declining else {
            rapidDeclineNotified = false
            chargerPowerNotified = false
            return
        }
        // AC-615 is restore-context specific ("恢复后电量下降"): only pause
        // + notify "电源不足" when a restore is in progress or just finished.
        // An idle AC decline (weak charger, no restore) is the charger-
        // insufficient case (AC-619) and must NOT pause the gate (S5).
        if restoreContext && processKiller.restoreGateState != .delayedLowBattery {
            // AC-807: a restore that drains the battery on AC means the
            // charger cannot cover the added load — the same actionable
            // root cause as the static check, so name it that way.
            processKiller.restoreGateState = .delayedLowBattery
            processKiller.restoreGateReason = .insufficientCharger
            chargerPowerNotified = true
            postSystemNotification(powerHintBody(loc("Charger power insufficient — use a higher power charger",
                                                     "充电器功率不足，请更换更大功率的充电器进行充电")))
        }
        if status.rapidDecline && !rapidDeclineNotified {
            rapidDeclineNotified = true
            postSystemNotification(loc("Power consumption high — check connected apps", "消耗过大，建议处理"))
        }
        // AC-619: below 80% yet still draining while on AC -> the charger
        // cannot keep up; name the root cause and suggest a larger charger.
        if shouldWarnChargerPower(batteryPercentage: pct,
                                  onAC: !batteryMonitor.isOnBattery,
                                  declining: true)
            && !chargerPowerNotified {
            chargerPowerNotified = true
            postSystemNotification(powerHintBody(loc("Charger power insufficient — use a higher power charger",
                                                     "充电器功率不足，请更换更大功率的充电器进行充电")))
        }
    }

    /// AC-602: at >= 20% on AC the plain low-battery gate resumes by itself.
    /// Only `.lowBattery` resumes here (B1); a user pause or a charger gate
    /// keeps holding.
    private func resumeLowBatteryGateIfNeeded(pct: Double) {
        guard !batteryMonitor.isOnBattery,
              !shouldDelayAutoRestore(batteryPercentage: pct),
              processKiller.restoreGateState == .delayedLowBattery,
              processKiller.restoreGateReason == .lowBattery,
              !processKiller.isRestoring else { return }
        clearChargerGateTimers()
        processKiller.restoreGateState = .idle
        postSystemNotification(powerHintBody(loc("Battery sufficient, restore started", "电量充足，开始恢复")))
        queuePowerAction(isOnBattery: false)
    }

    /// Holds auto-restore because the charger is far too weak for the battery
    /// level (AC-807): the pending list is kept, the user is told to use a
    /// bigger charger, and the 30s poll releases the hold once the battery is
    /// back above 20% or a stronger adapter arrives.
    func holdAutoRestoreForChargerPower(context: LogContext) {
        processKiller.restoreGateState = .delayedLowBattery
        processKiller.restoreGateReason = .insufficientCharger
        chargerPowerNotified = true
        context.log("充电器功率不足（总功率 < 本机推荐×50%），自动恢复延缓，待恢复列表保留")
        postSystemNotification(powerHintBody(loc("Charger power insufficient — use a higher power charger",
                                                 "充电器功率不足，请更换更大功率的充电器进行充电")))
        // No cooldown: the 30s gate poll resumes the restore on its own.
        powerActionInProgress = false
        syncLowBatteryGateTimer()
    }

    /// Which port is delivering power, for the gate log only (CHANGE-099):
    /// 用户换不同充电器 / 不同口测试时要能对上号。Empty when the port cannot be
    /// resolved, so the log line degrades to what it printed before.
    func chargerPortLogText() -> String {
        guard let port = ChargerPortReader().activePort() else { return "" }
        return "，\(port.logText)"
    }

    /// Holds auto-restore while the delivered power is unusable (AC-808)
    /// instead of restoring blind, and picks the copy that matches what the
    /// readings actually show: nothing read yet, read but the battery current
    /// unknown, or attached while the battery is draining. The reason is
    /// refreshed on every battery callback, so it changes only when the state
    /// changes.
    func holdAutoRestoreForUnusableChargerPower(context: LogContext) {
        processKiller.restoreGateState = .delayedLowBattery
        guard let reason = chargerPowerHoldReason else { return }
        processKiller.restoreGateReason = reason
        let handshake = chargerPowerEvidenceSummary().text
        let reading = powerLoadReader.currentPowerWatts().map { String(format: "%.2fW", $0) } ?? "未读到"
        let amperage = powerLoadReader.batteryAmperageMilliamps()
            .map { String(format: "%.0fmA", $0) } ?? "未读到"
        switch reason {
        case .chargerNotSupplying:
            chargerPowerWaitTimer?.invalidate()
            chargerPowerWaitTimer = nil
            context.log("\(handshake)\(chargerAdapterLogText())、实际输入 \(reading)、电池电流 \(amperage)（放电中）\(chargerPortLogText())，充电器未在供电，恢复暂缓")
            postSystemNotification(powerHintBody(loc("Charger not supplying power — check the cable",
                                                     "充电器未在供电，请检查充电线是否插稳")))
        case .chargerPowerUnread:
            context.log("未读取到充电器握手功率、电池电流 \(amperage)，暂缓恢复，待读到功率后再判定")
            postSystemNotification(powerHintBody(loc("Charger power not read yet — restore on hold",
                                                     "暂未读取到充电器充电功率，恢复暂缓")))
        default:
            context.log("\(handshake)（<5W）、实际输入 \(reading)、电池电流 \(amperage)，功率未确认，恢复暂缓，待读到电量变化信息再判定")
            postSystemNotification(powerHintBody(loc("Reading charger power — restore on hold",
                                                     "正在读取充电器功率，恢复暂缓")))
        }
        if isChargerPowerWaitReason(reason), reason != .chargerNotSupplying {
            armChargerPowerWaitTimer()
        }
        // 「未在供电」has no timeout but still needs a watcher: the battery
        // callback is the only other trigger and it stays silent while the
        // percentage does not change (真机 2026-12-27：一直停在「未在供电」).
        if reason == .chargerNotSupplying {
            startChargerPowerRecoveryPoll()
        }
        powerActionInProgress = false
        syncLowBatteryGateTimer()
    }

    /// Keeps the hold's reason in step with the live readings (AC-808): while
    /// held for an unusable reading, the reason flips between "not read yet",
    /// "reading" and "not supplying" as the input power / battery current
    /// change. No notification is re-sent — only the state and copy update.
    func updateChargerPowerHoldReason() {
        guard processKiller.restoreGateState == .delayedLowBattery else { return }
        let current = processKiller.restoreGateReason
        // 读取失败态同样要跟着读数走（真机 2026-12-27 反馈）：判定失败后握手功率
        // 照样能读到（65W）、电流也回来了，若把它当终态，弹窗就一直停在
        // 「充电器功率读取失败」，而实际已经可以判定——恢复等待态、重新计时。
        if current == .chargerPowerReadFailed {
            guard let next = chargerPowerHoldReason, isChargerPowerWaitReason(next) else { return }
            processKiller.restoreGateReason = next
            logger("充电器功率读取失败后重新判定: \(chargerPowerHoldLabel(next))")
            // Fresh 90s budget only for the waiting reasons: 「未在供电」 is a
            // verdict (the battery is actually draining), so it must not cycle
            // into read-failure every 90s.
            if next != .chargerNotSupplying {
                armChargerPowerWaitTimer()
            }
            syncLowBatteryGateTimer()
            return
        }
        guard isChargerPowerWaitReason(current),
              let next = chargerPowerHoldReason,
              current != next else { return }
        processKiller.restoreGateReason = next
        logger("恢复门控原因更新: \(chargerPowerHoldLabel(next))")
    }

    /// Keeps watching a read-failure hold: 30s battery polls do not re-publish
    /// `batteryPercentage` when it does not change (100% finishing charge), so
    /// `handleBatteryPercentageChange` never fires and the state would stay
    /// failed even after the readings become usable (真机 2026-12-27：握手 65W、
    /// 实时功率低下、文案一直停在「读取失败」). Polls the gate directly instead.
    func startChargerPowerRecoveryPoll() {
        chargerPowerRecoveryTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard !self.batteryMonitor.isOnBattery else {
                self.chargerPowerRecoveryTimer?.invalidate()
                self.chargerPowerRecoveryTimer = nil
                return
            }
            self.evaluateChargerPowerWatch()
        }
        timer.tolerance = 2
        chargerPowerRecoveryTimer = timer
    }

    /// One charger-watch tick (v0.2.8 CHANGE-098/102/103). Runs every 5s while
    /// on AC for two reasons:
    /// ① release a held gate as soon as usable readings return — the battery
    ///   callback never fires when the percentage stops changing;
    /// ② re-judge the adapters, because 用户口径 2026-12-27「订阅插电状态变化」：
    ///   plugging/unplugging one of several chargers keeps the AC state, so
    ///   IOKit reports **no** power event and a 「留存的弱充电器」would never be
    ///   noticed. Without the tick the weak-charger verdict (and the suspend
    ///   action that follows it) would freeze until some unrelated callback.
    func evaluateChargerPowerWatch() {
        if processKiller.restoreGateState == .delayedLowBattery {
            switch processKiller.restoreGateReason {
            case .chargerPowerReadFailed, .chargerNotSupplying:
                // Usable readings after a failure release through the same 3s
                // re-check as the waiting states; nothing usable keeps the hold.
                if chargerPowerHoldReason == nil {
                    if shouldClearChargerPowerGate(declining: false) {
                        confirmChargerPowerThenRestore()
                        return
                    }
                } else {
                    updateChargerPowerHoldReason()
                }
            case .chargerPowerUnread, .chargerPowerPending:
                updateChargerPowerHoldReason()
            case .insufficientCharger:
                if shouldClearChargerPowerGate(declining: false) {
                    confirmChargerPowerThenRestore()
                    return
                }
            default:
                break
            }
        }
        guard !powerActionInProgress, !processKiller.isRestoring else { return }
        // 接电却在放电（CHANGE-104）：适配器在位但机器在用电池，按「未在供电」处理。
        let notSupplying = chargerPowerHoldReason == .chargerNotSupplying
        switch chargerPowerDispatch(insufficient: isChargerPowerInsufficient,
                                    batteryPercent: batteryMonitor.batteryPercentage,
                                    onAC: true,
                                    suspended: chargerSuspensionActive,
                                    notSupplying: notSupplying) {
        case .suspend:
            suspendSelectedForChargerHold(reason: notSupplying ? .chargerNotSupplying : .insufficientCharger,
                                          context: LogContext(name: "chargerWatch"))
        case .restore:
            restoreAfterChargerSuspension()
        case .none:
            break
        }
    }

    /// Stops the selected apps on AC because the chargers cannot carry the load
    /// (v0.2.8 CHANGE-103/104, 用户口径 2026-12-27): either the adapter is attached
    /// but the Mac still draws from the battery (`.chargerNotSupplying`), or the
    /// total power is below 推荐×50% while the battery is under 20%
    /// (`.insufficientCharger`). Both take the same terminate path as a battery
    /// transition — 只有文案与通知不同。
    func suspendSelectedForChargerHold(reason: RestoreGateReason, context: LogContext) {
        chargerSuspensionActive = true
        processKiller.cancelRestore()
        processKiller.restoreGateState = .delayedLowBattery
        processKiller.restoreGateReason = reason
        // Watch the chargers directly: removing one of several adapters does not
        // flip the AC state, so no IOKit power event reports the change.
        startChargerPowerRecoveryPoll()
        let notSupplying = reason == .chargerNotSupplying
        let cause = notSupplying
            ? "充电器未在供电（插着却在用电池）"
            : "充电器功率不足（总功率 < 本机推荐×50% 且电量 <20%）"
        guard processKiller.pendingRestoreCount == 0 else {
            context.log("\(cause)，选中程序已在挂起状态，不再重复终止")
            powerActionInProgress = false
            return
        }
        context.log("\(cause)，挂起选中程序")
        guard autoKillEnabled else {
            context.log("autoKill 未启用，跳过挂起")
            // 没有挂起任何程序就没有 episode：标志留着会让 chargerPowerDispatch
            // 之后一律返回 .none，本 AC 时段内的挂起动作被永久抑制。
            chargerSuspensionActive = false
            powerActionInProgress = false
            return
        }
        // 角落通知（用户口径 + gate-copy-matrix §2.3）：与 AC-808④ 的读取失败
        // 同渠道。系统通知依赖用户授权，拒绝授权时这条提示会完全消失，而挂起
        // 是个必须被看见的动作，所以走菜单栏角落提示。
        menuBarManager?.showBriefNotification(
            notSupplying
                ? loc("Charger not supplying power — check the cable",
                      "充电器未在供电，请检查充电线")
                : loc("Charger power insufficient — apps suspended",
                      "充电器功率不足，已挂起选中程序"),
            duration: 8)
        processKiller.killSelected(appLister.apps, context: context.child("killSelected")) { [weak self] in
            guard let self = self else { return }
            self.appLister.refreshAppList()
            self.refreshBadge()
            // Nothing was actually suspended (the selected apps were not
            // running), so there is no episode to protect: keeping the flag
            // would make every later `chargerPowerDispatch` return `.none`
            // for the rest of this AC session (impl-audit N1, CHANGE-107).
            if self.processKiller.pendingRestoreCount == 0 {
                self.chargerSuspensionActive = false
            }
            self.powerActionInProgress = false
        }
    }

    /// Arms the one-shot wait budget for an unusable reading (AC-808). Re-armed
    /// on every fresh plug-in (the hold is re-established), so the 90s counts
    /// the whole time the readings stayed unusable.
    func armChargerPowerWaitTimer() {
        chargerPowerWaitTimer?.invalidate()
        // 「未在供电」is a verdict, not a wait: a 90s budget there would cycle
        // verdict → read-failure → verdict forever (真机 2026-12-27 00:49/00:51).
        guard processKiller.restoreGateReason != .chargerNotSupplying else {
            chargerPowerWaitTimer = nil
            return
        }
        let timer = Timer.scheduledTimer(withTimeInterval: AppDelegate.chargerPowerReadTimeout,
                                         repeats: false) { [weak self] _ in
            self?.chargerPowerWaitTimer = nil
            self?.judgeChargerPowerReadFailed()
        }
        timer.tolerance = 5
        chargerPowerWaitTimer = timer
    }

    /// The wait budget expired (AC-808): judge the reading as failed and keep
    /// the gate held until the charger is plugged in again. Releasing on time
    /// alone would restore apps while the Mac may still be drawing from the
    /// battery (异常耗电), so this never clears the gate.
    func judgeChargerPowerReadFailed() {
        guard !batteryMonitor.isOnBattery,
              processKiller.restoreGateState == .delayedLowBattery,
              isChargerPowerWaitReason(processKiller.restoreGateReason) else { return }
        processKiller.restoreGateReason = .chargerPowerReadFailed
        logger("充电器功率读取超时（\(Int(AppDelegate.chargerPowerReadTimeout))s 未读到可用功率），判定读取失败，暂停恢复，读数恢复可用即自动重判")
        // 角落通知（用户口径）：只提示异常，不恢复；下一次插电重新判定。
        menuBarManager?.showBriefNotification(
            loc("This charge looks abnormal — check the charger and cable",
                "本次充电存在异常，请检查充电器与连接"),
            duration: 8)
        // The battery poll alone is not enough here: it re-publishes
        // `batteryPercentage` only when the value changes. Watch the readings
        // directly so a usable handshake can lift the failure without a replug.
        // The poll also covers 「未在供电」: that verdict has no timeout, so
        // without it the copy would stay until some unrelated battery event.
        startChargerPowerRecoveryPoll()
        syncLowBatteryGateTimer()
    }

    /// Drops the gate's timers when it is released (restore started / unplug).
    func clearChargerGateTimers() {
        chargerPowerConfirmTimer?.invalidate()
        chargerPowerConfirmTimer = nil
        chargerPowerWaitTimer?.invalidate()
        chargerPowerWaitTimer = nil
        chargerPowerRecoveryTimer?.invalidate()
        chargerPowerRecoveryTimer = nil
    }

    /// Chinese label of a hold reason, for the reason-change log line.
    private func chargerPowerHoldLabel(_ reason: RestoreGateReason) -> String {
        switch reason {
        case .chargerPowerUnread: return "暂未读取到充电器功率"
        case .chargerPowerPending: return "正在读取充电器功率"
        case .chargerPowerReadFailed: return "读取失败（已恢复为等待）"
        default: return "充电器未在供电"
        }
    }

    /// Whether the held gate is one the 30s poll must watch: the low-battery
    /// gate and the charger gates all recover on their own once the condition
    /// clears, so each of them needs the poll.
    var chargerGateNeedsPoll: Bool {
        processKiller.restoreGateReason == .lowBattery
            || processKiller.restoreGateReason == .insufficientCharger
            || isChargerPowerWaitReason(processKiller.restoreGateReason)
            // 读取失败态也要继续看：握手功率照样能读到、电流也会回来（真机
            // 2026-12-27 反馈「读取握手成功、实时功率低下，下面的文案不对」）。
            || processKiller.restoreGateReason == .chargerPowerReadFailed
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
            guard !self.batteryMonitor.isOnBattery,
                  !self.processKiller.isRestoring,
                  self.processKiller.restoreGateState == .delayedLowBattery,
                  self.chargerPowerHoldReason == nil,
                  !self.isChargerInsufficiencyHoldActive else {
                logger("充电器功率复检未通过（读数回落或仍在放电），继续暂缓恢复")
                return
            }
            self.clearChargerGateTimers()
            self.processKiller.restoreGateState = .idle
            // 判定详情留档（用户要看「拿到了什么详情」）：握手 / 实时 / 电流。
            let handshake = self.chargerPowerEvidenceSummary().text
            let live = self.powerLoadReader.currentPowerWatts().map { String(format: "%.2fW", $0) } ?? "未读到"
            let amps = self.powerLoadReader.batteryAmperageMilliamps().map { String(format: "%.0fmA", $0) } ?? "未读到"
            logger("充电器判定通过：\(handshake)\(self.chargerAdapterLogText())、实际输入 \(live)、电池电流 \(amps)\(self.chargerPortLogText())，开始恢复")
            self.postSystemNotification(self.powerHintBody(
                loc("Charger power sufficient, restore started", "充电功率充足，开始恢复")))
            self.queuePowerAction(isOnBattery: false)
        }
        timer.tolerance = 0.5
        chargerPowerConfirmTimer = timer
    }

    /// True once the charger gate may clear: still on AC, nothing restoring,
    /// the gate is held for a charger reason, the battery stopped draining, and
    /// the condition that caused the hold is gone — a usable reading arrived
    /// for the waiting states, a strong enough adapter (or ≥ 20% battery) for
    /// the insufficient one.
    func shouldClearChargerPowerGate(declining: Bool) -> Bool {
        guard !batteryMonitor.isOnBattery,
              !processKiller.isRestoring,
              processKiller.restoreGateState == .delayedLowBattery,
              !declining else { return false }
        switch processKiller.restoreGateReason {
        case .insufficientCharger:
            // 静态（弱充电器）：换到够用的充电器，或电量回到 20% 以上即放行
            // （用户口径：≥20% 一律依次恢复）；动态（恢复把电量拉下去）：上面已
            // 要求止跌。
            return !isChargerInsufficiencyHoldActive
        case .chargerPowerUnread, .chargerPowerPending, .chargerNotSupplying, .chargerPowerReadFailed:
            // 「未在供电」同样要能自己解除：battery 回调不可靠（百分比不变时
            // 不重发），5s 恢复轮询覆盖了它，读数可用即经 3s 复检放行。
            return chargerPowerHoldReason == nil
        default:
            return false
        }
    }
}
