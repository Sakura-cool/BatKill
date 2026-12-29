//  AppDelegate+ChargerGate.swift
//  BatKill
//
//  Charger restore gates + AC charger-power observation.
//
//  v0.3.0 (AC-1001~AC-1013) replaced the old "charger power" gate states
//  (`.chargerPowerUnread` / `.chargerPowerPending` / `.chargerNotSupplying` /
//  `.chargerPowerReadFailed`) with observation + prompt:
//    - plugging in restores the selected apps as usual (AC-1001);
//    - the 5s watch samples battery current / live input / handshake power
//      into a 60s window (`ChargerPowerMonitor`) and, once the smoothed
//      current has drained for 15s and the AC episode is 90s old, raises ONE
//      prompt (system notification + corner prompt, AC-1003 / AC-1013);
//    - nothing is suspended automatically (AC-1010): the user decides via
//      「停止选中程序」/「暂不处理」, and the stop reuses the battery path.
//
//  The AC-807 weak-charger gate (`.insufficientCharger`: total power below
//  推荐×50% **and** battery below 20%) is unchanged.
//
//  Extracted from `AppDelegate` (which sits on SwiftLint's 1000-line
//  file_length gate): the decisions stay short enough to read at a glance and
//  the copy lives next to the other gate messages.

import Foundation

/// Where the current AC episode is in the "charger cannot keep up" prompt flow.
enum ChargerPromptState: Equatable {
    /// Observation only — no prompt raised yet.
    case idle
    /// The prompt has been raised this AC episode (no repeat).
    case prompted
    /// The user chose 「暂不处理」: no further prompt this AC episode.
    case dismissed
}

extension AppDelegate {
    // MARK: - AC-807 weak-charger gate (unchanged)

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

    // MARK: - AC episode lifecycle (v0.3.0 AC-1001 / AC-1012)

    /// Starts a new AC episode: fresh observation window, no prompt raised,
    /// user stop cleared. Called when the Mac enters AC power.
    func beginChargerPowerEpisode(now: Date = Date()) {
        chargerPowerMonitor.reset()
        chargerEpisodeStartedAt = now
        chargerPromptState = .idle
        chargerUserStopActive = false
        chargerSuspensionActive = false
        logger("充电器功率观测重置：新的交流电时段")
    }

    /// Ends the AC episode (unplugged): drops the window and the prompt state.
    func endChargerPowerEpisode() {
        chargerPowerMonitor.reset()
        chargerEpisodeStartedAt = nil
        chargerPromptState = .idle
        chargerUserStopActive = false
        chargerSuspensionActive = false
    }

    // MARK: - 5s charger watch (AC only)

    /// One charger-watch tick (v0.3.0 AC-1002 / AC-1009 / AC-1011). Runs every
    /// 5s while on AC:
    /// ① sample the three readings into the rolling window;
    /// ② raise the prompt once when the smoothed drain holds (AC-1003);
    /// ③ keep the AC-807 weak-charger gate (`.insufficientCharger`) working:
    ///    suspend when a weak charger meets a low battery, restore when the
    ///    charger becomes strong enough.
    /// It never suspends the apps for a draining battery by itself (AC-1010).
    func evaluateChargerPowerWatch() {
        guard !batteryMonitor.isOnBattery else {
            chargerPowerRecoveryTimer?.invalidate()
            chargerPowerRecoveryTimer = nil
            return
        }
        let now = Date()
        chargerPowerMonitor.record(ChargerPowerSample(
            at: now,
            amperageMilliamps: powerLoadReader.batteryAmperageMilliamps(),
            inputWatts: powerLoadReader.currentPowerWatts(),
            handshakeWatts: powerLoadReader.totalInputWatts()))
        maybePromptForChargerPower(now: now)
        if chargerDrainLatch, chargerPowerMonitor.isSustainedClear(now: now) {
            chargerDrainLatch = false
            logger("充电器功率恢复稳定（平滑电流回到 −20mA 以上并持续 30s），提示状态解除")
        }

        guard !powerActionInProgress, !processKiller.isRestoring else { return }
        // AC-1010: once the user chose 「停止选中程序」, the watch must not
        // bring the apps back on its own — only a manual restore or a replug.
        guard !chargerUserStopActive else { return }
        switch chargerPowerDispatch(insufficient: isChargerPowerInsufficient,
                                    batteryPercent: batteryMonitor.batteryPercentage,
                                    onAC: true,
                                    suspended: chargerSuspensionActive) {
        case .suspend:
            suspendSelectedForChargerHold(reason: .insufficientCharger,
                                          context: LogContext(name: "chargerWatch"))
        case .restore:
            restoreAfterChargerSuspension()
        case .none:
            break
        }
    }

    // MARK: - Prompt (AC-1002 / AC-1003 / AC-1013)

    /// Raises the "charger cannot keep up" prompt once per AC episode, when
    /// the episode is at least 90s old and the smoothed current has drained
    /// for 15s (AC-1002 / AC-1009). Never suspends anything (AC-1010).
    func maybePromptForChargerPower(now: Date = Date()) {
        guard chargerPromptState == .idle else { return }
        guard let started = chargerEpisodeStartedAt,
              ChargerPowerMonitor.promptDue(
                  episodeAge: now.timeIntervalSince(started),
                  sustainedDrain: chargerPowerMonitor.isSustainedDrain(now: now)) else { return }
        let smoothed = chargerPowerMonitor.smoothedAmperage() ?? 0
        let input = chargerPowerMonitor.latest?.inputWatts
        let inputText = input.map { String(format: "%.2fW", $0) } ?? "未读到"
        chargerPromptState = .prompted
        chargerDrainLatch = true
        logger("充电器功率不足判定成立：平滑电流 \(Int(smoothed))mA 持续 ≥\(Int(ChargerPowerMonitor.enterDwellSeconds))s，实际输入 \(inputText)，提示用户（不自动挂起）")
        showChargerPowerPrompt(kind: ChargerPowerMonitor.promptKind(inputWatts: input))
    }

    /// Prompt copy per attribution (AC-1008): live input decides the wording.
    private func chargerPromptBody(kind: ChargerPowerPromptKind) -> String {
        switch kind {
        case .insufficient:
            return loc("Charger power is insufficient — the battery is still discharging. Use a higher-power charger",
                       "充电器功率不足，电池仍在放电，请更换更大功率充电器")
        case .notSupplying:
            return loc("Charger is not supplying power — the battery is still discharging",
                       "充电器未在供电，电池仍在放电")
        }
    }

    /// Both channels at once (AC-1013): a system notification with two
    /// actions and the corner prompt with two buttons.
    private func showChargerPowerPrompt(kind: ChargerPowerPromptKind) {
        let body = chargerPromptBody(kind: kind)
        postChargerPowerNotification(body: body)
        let stopTitle = loc("Stop selected apps", "停止选中程序")
        let dismissTitle = loc("Not now", "暂不处理")
        menuBarManager?.showBriefNotification(
            body,
            duration: 8,
            actions: [
                BriefNotificationAction(title: stopTitle) { [weak self] in
                    self?.handleChargerPromptStop()
                },
                BriefNotificationAction(title: dismissTitle) { [weak self] in
                    self?.handleChargerPromptDismiss()
                }
            ])
    }

    /// 「停止选中程序」(AC-1013): reuse the battery path — the selected apps
    /// are suspended exactly like a battery transition (SIGSTOP, restorable).
    func handleChargerPromptStop() {
        guard !chargerUserStopActive else { return }
        chargerUserStopActive = true
        logger("用户选择停止选中程序（充电器功率不足提示），沿用电池态路径挂起")
        let context = LogContext(name: "chargerPrompt")
        // Drop any lingering AC-807 gate so the watch cannot bring the apps
        // back by itself after the user's stop (AC-1010).
        clearChargerGateTimers()
        processKiller.restoreGateState = .idle
        processKiller.cancelRestore()
        processKiller.killSelected(appLister.apps, context: context) { [weak self] in
            guard let self else { return }
            self.appLister.refreshAppList()
            self.refreshBadge()
            self.menuBarManager?.showBriefNotification(
                loc("Selected apps stopped", "已停止选中程序"), duration: 8)
        }
    }

    /// 「暂不处理」(AC-1013): no further prompt until the next AC episode.
    func handleChargerPromptDismiss() {
        chargerPromptState = .dismissed
        logger("用户选择暂不处理（充电器功率不足提示），本 AC 时段不再提示")
    }

    // MARK: - Battery percentage callbacks (unchanged gates)

    /// Handles a battery-percentage change: low-battery gating (AC-601/602),
    /// decline warnings (AC-615~617), manual-override suppression (AC-618),
    /// and the AC-807 weak-charger gate.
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

    /// Stops the selected apps on AC because the weak chargers cannot carry the
    /// load (v0.2.8 CHANGE-103, AC-807): takes the same terminate path as a
    /// battery transition — 只有文案与通知不同。
    func suspendSelectedForChargerHold(reason: RestoreGateReason, context: LogContext) {
        chargerSuspensionActive = true
        processKiller.cancelRestore()
        processKiller.restoreGateState = .delayedLowBattery
        processKiller.restoreGateReason = reason
        // Watch the chargers directly: removing one of several adapters does not
        // flip the AC state, so no IOKit power event reports the change.
        startChargerPowerRecoveryPoll()
        let cause = "充电器功率不足（总功率 < 本机推荐×50% 且电量 <20%）"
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
            loc("Charger power insufficient — apps suspended", "充电器功率不足，已挂起选中程序"),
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

    /// The AC-807 weak-charger gate may clear: still on AC, nothing restoring,
    /// the gate is held for `.insufficientCharger`, the battery stopped
    /// draining, and the charger is strong enough again (or the battery is
    /// back above 20%).
    func shouldClearChargerPowerGate(declining: Bool) -> Bool {
        // AC-1010: after the user chose 「停止选中程序」 the watch must not
        // auto-restore — only a manual restore or a replug.
        guard !chargerUserStopActive,
              !batteryMonitor.isOnBattery,
              !processKiller.isRestoring,
              processKiller.restoreGateState == .delayedLowBattery,
              !declining else { return false }
        switch processKiller.restoreGateReason {
        case .insufficientCharger:
            // 静态（弱充电器）：换到够用的充电器，或电量回到 20% 以上即放行
            // （用户口径：≥20% 一律依次恢复）；动态（恢复把电量拉下去）：上面已
            // 要求止跌。
            return !isChargerInsufficiencyHoldActive
        default:
            return false
        }
    }

    /// Clears the charger gate after a short re-check. The battery telemetry
    /// blips from 0 up to a few watts for a single sample while the adapter
    /// still delivers nothing (真机 22:18:53：一次 ≥5W 读数就让恢复在「实际没供电」
    /// 时放行), so the gate takes a second look 3s later and only then releases.
    func confirmChargerPowerThenRestore() {
        guard chargerPowerConfirmTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.chargerPowerConfirmTimer = nil
            guard !self.chargerUserStopActive,
                  !self.batteryMonitor.isOnBattery,
                  !self.processKiller.isRestoring,
                  self.processKiller.restoreGateState == .delayedLowBattery,
                  !self.isChargerInsufficiencyHoldActive else {
                logger("充电器功率复检未通过（读数回落或仍在放电），继续暂缓恢复")
                return
            }
            self.clearChargerGateTimers()
            self.processKiller.restoreGateState = .idle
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

    /// Drops the gate's timers when it is released (restore started / unplug).
    func clearChargerGateTimers() {
        chargerPowerConfirmTimer?.invalidate()
        chargerPowerConfirmTimer = nil
        chargerPowerRecoveryTimer?.invalidate()
        chargerPowerRecoveryTimer = nil
    }

    /// Whether the held gate is one the 30s poll must watch: the low-battery
    /// gate and the weak-charger gate both recover on their own once the
    /// condition clears, so each of them needs the poll.
    var chargerGateNeedsPoll: Bool {
        processKiller.restoreGateReason == .lowBattery
            || processKiller.restoreGateReason == .insufficientCharger
    }

    /// 5s charger watch (v0.3.0): runs for the whole AC episode — it samples
    /// the readings for the prompt (AC-1002) and keeps the AC-807 gate alive.
    func startChargerPowerRecoveryPoll() {
        // Launching straight into AC never fires a battery-state change, so
        // the episode is started here when it is still missing (AC-1001).
        if chargerEpisodeStartedAt == nil {
            beginChargerPowerEpisode()
        }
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
}
