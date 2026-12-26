//  RestoreSchedulerTests.swift
//  BatKill Tests
//
//  Tests for the v0.2.6 restore scheduler (REQ-018):
//    - `restoreInterval(forCPU:)` boundary mapping
//    - `isPowerContactIssue(...)` 10s-window detection (injectable clock)
//    - `restoreCancelled` interruption preserving un-restored apps

import Foundation

final class RestoreSchedulerTests: TestCase {
    let name = "RestoreSchedulerTests"

    /// Original persisted restore lists, restored in `tearDown` so these tests
    /// do not pollute the persisted state for other test cases.
    private var originalKilled: [String]?
    private var originalSuspended: [String]?

    func setUp() {
        originalKilled = UserDefaults.standard.stringArray(forKey: "killedRestorePaths")
        originalSuspended = UserDefaults.standard.stringArray(forKey: "suspendedPaths")
    }

    func tearDown() {
        if let originalKilled {
            UserDefaults.standard.set(originalKilled, forKey: "killedRestorePaths")
        } else {
            UserDefaults.standard.removeObject(forKey: "killedRestorePaths")
        }
        if let originalSuspended {
            UserDefaults.standard.set(originalSuspended, forKey: "suspendedPaths")
        } else {
            UserDefaults.standard.removeObject(forKey: "suspendedPaths")
        }
    }

    func run() {
        testRestoreIntervalBoundaries()
        testPowerContactIssue()
        testContactIssuePromptContent()
        testRestoreCancellation()
        testGateDecision()
        testBatteryDeltaAnalysis()
        testChargerPowerWarning()
        testSerialScheduling()
        testNotificationGrouping()
        testOrderedRestorePaths()
        testPowerSlopePacing()
    }

    // MARK: - restoreInterval(forCPU:) boundaries

    func testRestoreIntervalBoundaries() {
        runTest("restoreInterval：<25 → 2s") {
            XCTAssertEqual(restoreInterval(forCPU: 24.9), 2)
            XCTAssertEqual(restoreInterval(forCPU: 0), 2)
            XCTAssertEqual(restoreInterval(forCPU: -1), 2, "负值按最近档（<25）处理")
        }

        runTest("restoreInterval：25 边界 → 4s") {
            XCTAssertEqual(restoreInterval(forCPU: 25), 4)
        }

        runTest("restoreInterval：49.9 → 4s") {
            XCTAssertEqual(restoreInterval(forCPU: 49.9), 4)
        }

        runTest("restoreInterval：50 边界 → 6s") {
            XCTAssertEqual(restoreInterval(forCPU: 50), 6)
        }

        runTest("restoreInterval：74.9 → 6s") {
            XCTAssertEqual(restoreInterval(forCPU: 74.9), 6)
        }

        runTest("restoreInterval：75 边界 → 10s") {
            XCTAssertEqual(restoreInterval(forCPU: 75), 10)
        }

        runTest("restoreInterval：100 → 10s（含超范围兜底）") {
            XCTAssertEqual(restoreInterval(forCPU: 100), 10)
            XCTAssertEqual(restoreInterval(forCPU: 200), 10, ">100 按最近档（>=75）处理")
        }
    }

    // MARK: - isPowerContactIssue(...)

    func testPowerContactIssue() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

        runTest("接触不良：10s 内 3 次翻转 → true") {
            let flips = [now, now.addingTimeInterval(-2), now.addingTimeInterval(-5)]
            XCTAssertTrue(isPowerContactIssue(flipTimes: flips, now: now))
        }

        runTest("接触不良：10s 内 2 次翻转 → false") {
            let flips = [now, now.addingTimeInterval(-5)]
            XCTAssertFalse(isPowerContactIssue(flipTimes: flips, now: now))
        }

        runTest("接触不良：3 次但窗口外（>10s）→ false") {
            let flips = [now, now.addingTimeInterval(-6), now.addingTimeInterval(-12)]
            XCTAssertFalse(isPowerContactIssue(flipTimes: flips, now: now))
        }

        runTest("接触不良：恰好 3 次（含窗口边界 10s）→ true") {
            let flips = [now, now.addingTimeInterval(-4), now.addingTimeInterval(-10)]
            XCTAssertTrue(isPowerContactIssue(flipTimes: flips, now: now, window: 10, threshold: 3))
        }

        runTest("接触不良：空/单次 → false") {
            XCTAssertFalse(isPowerContactIssue(flipTimes: [], now: now))
            XCTAssertFalse(isPowerContactIssue(flipTimes: [now], now: now))
        }

        runTest("接触不良：阈值可调（4 次、阈值 2 → true；阈值 5 → false）") {
            let flips = [now, now.addingTimeInterval(-1), now.addingTimeInterval(-3), now.addingTimeInterval(-8)]
            XCTAssertTrue(isPowerContactIssue(flipTimes: flips, now: now, threshold: 2))
            XCTAssertFalse(isPowerContactIssue(flipTimes: flips, now: now, threshold: 5))
        }
    }

    // MARK: - ContactIssuePrompt (AC-614 真机反馈：按最终电源态分支)

    func testContactIssuePromptContent() {
        runTest("弹窗内容：交流电态保留三项（暂停恢复/继续恢复/停止）") {
            let choices = ContactIssuePrompt.choices(onBattery: false)
            XCTAssertEqual(choices, [.pause, .ignore, .stop],
                "接电态应保留恢复相关选项（自动恢复仅在接电时发生）")
        }

        runTest("弹窗内容：电池态去掉恢复选项，仅「忽略/停止」") {
            let choices = ContactIssuePrompt.choices(onBattery: true)
            XCTAssertEqual(choices, [.ignore, .stop],
                "电池供电下自动恢复无意义，不应询问继续恢复（用户手动处理）")
            XCTAssertFalse(choices.contains(.pause),
                "电池态恢复早已中断，不应再提供「暂停恢复」")
            XCTAssertFalse(choices.contains(.ignore) == false,
                "电池态仍应允许忽略异常继续监控")
        }

        runTest("弹窗内容：「忽略」按钮在电池态与接电态文案不同") {
            let onAC = ContactIssuePrompt.title(.ignore, onBattery: false)
            let onBattery = ContactIssuePrompt.title(.ignore, onBattery: true)
            XCTAssertNotEqual(onAC, onBattery, "接电态提到「继续恢复」，电池态不应提恢复")
            XCTAssertTrue(onAC.contains("恢复"), "接电态应提及恢复: \(onAC)")
            XCTAssertFalse(onBattery.contains("恢复"), "电池态不应提及恢复: \(onBattery)")
        }

        runTest("弹窗内容：「暂停恢复」文案仅用于接电态选项") {
            XCTAssertEqual(
                ContactIssuePrompt.choices(onBattery: false).contains(.pause), true)
            XCTAssertEqual(
                ContactIssuePrompt.choices(onBattery: true).contains(.pause), false)
        }

        runTest("弹窗内容：单弹窗冷却为正且足够长，避免连续重复弹窗") {
            XCTAssertGreaterThan(ContactIssuePrompt.cooldown, 0,
                "冷却必须为正，否则检测会在冷却期内立即再次触发")
            XCTAssertGreaterThanOrEqual(ContactIssuePrompt.cooldown, 30,
                "冷却过短会在一次接触不良事件中重复弹窗")
        }

        runTest("弹窗内容：两种电源态都能给出非空正文") {
            XCTAssertFalse(ContactIssuePrompt.informative(onBattery: true).isEmpty)
            XCTAssertFalse(ContactIssuePrompt.informative(onBattery: false).isEmpty)
            XCTAssertTrue(ContactIssuePrompt.informative(onBattery: true).contains("电池供电"),
                "电池态正文应说明当前为电池供电")
        }

        runTest("降级弹窗（CHANGE-083）：弹窗期间拔电只留一个「知道了」选项") {
            let choices = ContactIssuePrompt.degradedChoices()
            XCTAssertEqual(choices.count, 1, "降级态必须只有一个选项")
            XCTAssertEqual(choices, [.pause],
                "拔电后恢复选项全部无意义，应收敛为单一确认（映射安全默认 .pause）")
            XCTAssertFalse(choices.contains(.ignore) || choices.contains(.stop),
                "降级态不应再提供恢复相关选项")
        }

        runTest("降级弹窗（CHANGE-083）：单按钮文案为「知道了」且不含「恢复」") {
            let title = ContactIssuePrompt.degradedTitle()
            XCTAssertTrue(title.contains("知道了"), "降级态是确认而非操作: \(title)")
            XCTAssertFalse(title.contains("恢复"), "降级态不应提恢复: \(title)")
        }

        runTest("降级弹窗（CHANGE-083）：正文说明电源已断开") {
            let body = ContactIssuePrompt.degradedInformative()
            XCTAssertFalse(body.isEmpty, "降级态正文不应为空")
            XCTAssertTrue(body.contains("断开"), "降级态正文应说明电源已断开: \(body)")
        }

        runTest("降级弹窗（CHANGE-083）：拔电需持续确认，避免虚接误判") {
            XCTAssertGreaterThan(ContactIssuePrompt.unplugConfirmDelay, 0,
                "确认时长必须为正，否则立即读取会把虚接误判为拔电")
            XCTAssertEqual(ContactIssuePrompt.unplugConfirmDelay, 5,
                "确认时长为 5s（真机验收反馈：立即读取可能虚接误判）")
        }
    }

    // MARK: - Restore cancellation (restoreCancelled)

    func testRestoreCancellation() {
        runTest("恢复取消：cancelRestore 置位取消标志且幂等") {
            let killer = ProcessKiller()
            XCTAssertFalse(killer.restoreCancelled, "初始不应处于取消状态")
            killer.cancelRestore()
            XCTAssertTrue(killer.restoreCancelled, "cancelRestore 应置位取消标志")
            killer.cancelRestore()
            XCTAssertTrue(killer.restoreCancelled, "重复 cancelRestore 应保持置位")
        }

        runTest("恢复取消：restoreCancelled 中断保留未恢复项") {
            // Seed a pending restore list of three apps. The sleep hook cancels
            // the sequence during the wait after the first app restores; the
            // loop breaks at the next cancellation check and leaves the
            // un-restored app(s) in the pending list (AC-612/AC-613).
            let paths = ["/tmp/bk-test-A.app", "/tmp/bk-test-B.app", "/tmp/bk-test-C.app"]
            UserDefaults.standard.set(paths, forKey: "killedRestorePaths")
            UserDefaults.standard.removeObject(forKey: "suspendedPaths")

            let killer = ProcessKiller()
            var completed = false
            let hooks = RestoreTestHooks(sleep: { _ in killer.cancelRestore() })
            killer.restoreSequential(using: [], manual: true,
                                     testHooks: hooks,
                                     completion: { completed = true })

            // Pump the main run loop so queued main-thread work (state updates
            // + completion) can execute while the background sequence runs.
            let deadline = Date().addingTimeInterval(5)
            while !completed && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertTrue(completed, "恢复序列应完成")
            // Flush the completion's async UserDefaults write.
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))

            // Order is deterministic (`orderedRestorePaths` preserves the pending
            // list order); the cancel lands during the wait after the first
            // app, so the first two are processed and the third is preserved.
            // All 3 are `.app` paths that always
            // "restore" (no real launch for non-existent paths), so 2 of 3 are
            // processed before the cancel takes effect.
            let remaining = UserDefaults.standard.stringArray(forKey: "killedRestorePaths") ?? []
            XCTAssertEqual(remaining.count, 1, "取消中断后应恰好保留 1 个未恢复项")
            XCTAssertTrue(paths.contains(remaining[0]), "保留项应为原始待恢复项之一")
            let restoredCount = paths.filter { !remaining.contains($0) }.count
            XCTAssertEqual(restoredCount, 2, "取消前已恢复的 2 项应从待恢复列表清除")

            XCTAssertFalse(killer.isRestoring, "恢复状态应复位")
            XCTAssertFalse(killer.restoreCancelled, "取消标志应在完成时复位")
            XCTAssertEqual(killer.restoreDone, 0, "进度计数应复位")
            XCTAssertEqual(killer.restoreTotal, 0, "进度总数应复位")
        }
    }

    // MARK: - Low-battery gate decision (UT-011 / UT-012, AC-601/602)

    func testGateDecision() {
        runTest("门控：<20% → 延缓自动恢复") {
            XCTAssertTrue(shouldDelayAutoRestore(batteryPercentage: 0))
            XCTAssertTrue(shouldDelayAutoRestore(batteryPercentage: 19.9))
        }
        runTest("门控：=20%（含边界）→ 不延缓（进入恢复）") {
            XCTAssertFalse(shouldDelayAutoRestore(batteryPercentage: 20))
            XCTAssertFalse(shouldDelayAutoRestore(batteryPercentage: 50))
            XCTAssertFalse(shouldDelayAutoRestore(batteryPercentage: 100))
        }
    }

    // MARK: - Battery drain analysis (UT-015 / UT-016, AC-615/616)

    func testBatteryDeltaAnalysis() {
        let now = Date()
        func snap(_ pcts: [Double], at offsets: [TimeInterval]) -> [(time: Date, pct: Double)] {
            zip(pcts, offsets).map { (time: now.addingTimeInterval($1), pct: $0) }
        }

        runTest("电量Δ：接电且下降 → declining，非快速（Δ<5%/10s）") {
            let s = snap([50, 48], at: [-8, 0])   // 10s 内降 2 点
            let r = analyzeBatteryDelta(snapshots: s, now: now, onAC: true)
            XCTAssertTrue(r.declining)
            XCTAssertFalse(r.rapidDecline)
        }
        runTest("电量Δ：快速下降（Δ≥5%/10s）→ rapidDecline") {
            let s = snap([50, 44.9], at: [-9, 0])  // 9s 内降 5.1 点
            let r = analyzeBatteryDelta(snapshots: s, now: now, onAC: true)
            XCTAssertTrue(r.declining)
            XCTAssertTrue(r.rapidDecline)
        }
        runTest("电量Δ：Δ=5 恰好 10s → rapid（含边界）") {
            let s = snap([50, 45], at: [-10, 0])
            let r = analyzeBatteryDelta(snapshots: s, now: now, onAC: true)
            XCTAssertTrue(r.rapidDecline)
        }
        runTest("电量Δ：窗口外（>10s 且 Δ≥5）→ 非 rapid") {
            let s = snap([50, 44.9], at: [-11, 0])
            let r = analyzeBatteryDelta(snapshots: s, now: now, onAC: true)
            XCTAssertTrue(r.declining)
            XCTAssertFalse(r.rapidDecline)
        }
        runTest("电量Δ：电池供电（非接电）→ 不标记（自然耗电预期）") {
            let s = snap([50, 44.9], at: [-9, 0])
            let r = analyzeBatteryDelta(snapshots: s, now: now, onAC: false)
            XCTAssertFalse(r.declining)
            XCTAssertFalse(r.rapidDecline)
        }
        runTest("电量Δ：上涨/空窗口 → 不标记") {
            let up = snap([44.9, 50], at: [-9, 0])
            XCTAssertFalse(analyzeBatteryDelta(snapshots: up, now: now, onAC: true).declining)
            XCTAssertFalse(analyzeBatteryDelta(snapshots: [], now: now, onAC: true).declining)
        }
    }

    // MARK: - Charger power warning (AC-619)

    func testChargerPowerWarning() {
        runTest("充电器功率：<80% + 接电 + 下降 → 警告") {
            XCTAssertTrue(shouldWarnChargerPower(batteryPercentage: 0, onAC: true, declining: true))
            XCTAssertTrue(shouldWarnChargerPower(batteryPercentage: 79.9, onAC: true, declining: true))
        }
        runTest("充电器功率：=80%（含边界）→ 不警告") {
            XCTAssertFalse(shouldWarnChargerPower(batteryPercentage: 80, onAC: true, declining: true))
            XCTAssertFalse(shouldWarnChargerPower(batteryPercentage: 100, onAC: true, declining: true))
        }
        runTest("充电器功率：电池供电（非接电）→ 不警告") {
            XCTAssertFalse(shouldWarnChargerPower(batteryPercentage: 50, onAC: false, declining: true))
        }
        runTest("充电器功率：电量上升（非下降）→ 不警告") {
            XCTAssertFalse(shouldWarnChargerPower(batteryPercentage: 50, onAC: true, declining: false))
        }
    }

    // MARK: - Serial scheduling (UT-017, AC-603/604)

    func testSerialScheduling() {
        runTest("依次调度：串行有序 + CPU 感知间隔（每段时间一个）") {
            let paths = ["/tmp/bk-seq-A.app", "/tmp/bk-seq-B.app", "/tmp/bk-seq-C.app"]
            UserDefaults.standard.set(paths, forKey: "killedRestorePaths")
            UserDefaults.standard.removeObject(forKey: "suspendedPaths")

            let killer = ProcessKiller()
            var sleepIntervals: [TimeInterval] = []
            let cpuSamples: [Double] = [10, 80]   // 两个间隔：10%→2s, 80%→10s
            var cpuIdx = 0
            var completed = false
            let hooks = RestoreTestHooks(
                loadSampler: {
                    let v = cpuSamples[min(cpuIdx, cpuSamples.count - 1)]
                    cpuIdx += 1
                    return v
                },
                // Deterministic power profile: ample headroom keeps the
                // power-slope interval at the 2s floor, so the assertion checks
                // CPU pacing only. Without this the test reads the real charger
                // state and fails whenever the battery is charging hard
                // (headroom ≈ 0 → interval 20s).
                powerSampler: { PowerSample(power: 10, charger: 65, health: 1, level: 0.9) },
                sleep: { sleepIntervals.append($0) },
                suppressCompletionNotification: true)
            killer.restoreSequential(using: [], manual: true, testHooks: hooks,
                                     completion: { completed = true })

            let deadline = Date().addingTimeInterval(5)
            while !completed && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertTrue(completed, "恢复序列应完成")
            XCTAssertEqual(sleepIntervals.count, 2, "3 个应用间应有 2 次间隔等待")
            XCTAssertEqual(sleepIntervals[0], 2, "CPU 10% → 间隔 2s")
            XCTAssertEqual(sleepIntervals[1], 10, "CPU 80% → 间隔 10s")
            XCTAssertEqual(cpuIdx, 2, "两个间隔各采样一次 CPU")
            XCTAssertFalse(killer.isRestoring, "恢复状态应复位")
            XCTAssertEqual(killer.restoreDone, 0, "进度计数应复位")
            XCTAssertEqual(killer.restoreTotal, 0, "进度总数应复位")
        }
    }

    // MARK: - Kill notification grouping (UT-018, AC-609)
    func testNotificationGrouping() {
        runTest("通知分组：按暂停方式分组 + 失败组") {
            let apps = [
                AppItem(name: "A", bundleIdentifier: nil, path: "/A.app",
                        processName: "A", isSelected: true, isSystemApp: false,
                        category: .application, serviceLabel: nil,
                        suspendStrategy: .suspend),
                AppItem(name: "B", bundleIdentifier: nil, path: "/B.app",
                        processName: "B", isSelected: true, isSystemApp: false,
                        category: .application, serviceLabel: nil,
                        suspendStrategy: .graceful),
                AppItem(name: "C", bundleIdentifier: nil, path: "/C.app",
                        processName: "C", isSelected: true, isSystemApp: false,
                        category: .application, serviceLabel: nil,
                        suspendStrategy: .force),
                AppItem(name: "D", bundleIdentifier: nil, path: "/D.app",
                        processName: "D", isSelected: true, isSystemApp: false,
                        category: .application, serviceLabel: nil,
                        suspendStrategy: .graceful)
            ]
            let results: [String: Bool] = ["A": true, "B": true, "C": false, "D": true, "E": true]
            let groups = groupKillNotifications(apps: apps, results: results)
            XCTAssertEqual(groups.suspended, ["A"], "挂起组")
            XCTAssertEqual(groups.graceful, ["B", "D"], "优雅组（保序）")
            XCTAssertEqual(groups.force, [], "强制组（C 失败，不入成功组）")
            XCTAssertEqual(groups.failed, ["C"], "失败组")
        }
        runTest("通知分组：成功全挂起 → 仅挂起组非空") {
            let apps = [
                AppItem(name: "X", bundleIdentifier: nil, path: "/X.app",
                        processName: "X", isSelected: true, isSystemApp: false,
                        category: .application, serviceLabel: nil,
                        suspendStrategy: .suspend)
            ]
            let groups = groupKillNotifications(apps: apps, results: ["X": true])
            XCTAssertEqual(groups.suspended, ["X"])
            XCTAssertTrue(groups.graceful.isEmpty)
            XCTAssertTrue(groups.force.isEmpty)
            XCTAssertTrue(groups.failed.isEmpty)
        }
        runTest("通知分组：空结果 → 全空（无 body）") {
            let groups = groupKillNotifications(apps: [], results: [:])
            XCTAssertTrue(groups.suspended.isEmpty)
            XCTAssertTrue(groups.graceful.isEmpty)
            XCTAssertTrue(groups.force.isEmpty)
            XCTAssertTrue(groups.failed.isEmpty)
        }
    }

    // MARK: - Ordered restore path union (S3, AC-603)

    func testOrderedRestorePaths() {
        runTest("保序并集：保留待恢复列表原顺序（killed 先，suspended 后）") {
            let paths = orderedRestorePaths(
                ["/A.app", "/B.app", "/C.app"],
                ["/B.app", "/D.app"])
            XCTAssertEqual(paths, ["/A.app", "/B.app", "/C.app", "/D.app"],
                           "应保留 killed 顺序 + suspended 去重追加，不因 Set 打乱")
        }
        runTest("保序并集：空列表 → 空") {
            XCTAssertEqual(orderedRestorePaths([], []), [])
        }
        runTest("保序并集：仅 suspended") {
            XCTAssertEqual(orderedRestorePaths([], ["/X.app", "/Y.app"]), ["/X.app", "/Y.app"])
        }
        runTest("保序并集：完全重叠 → killed 顺序（无重复）") {
            XCTAssertEqual(orderedRestorePaths(["/A.app", "/B.app"], ["/A.app", "/B.app"]),
                           ["/A.app", "/B.app"])
        }
    }

    // MARK: - Power-slope restore pacing (v0.2.6, AC-620)

    func testPowerSlopePacing() {
        // allowedPowerSlope: dynamic, never hard-coded. Healthy + ample headroom
        // must permit a higher slope than aged / low-charge / tight-headroom states.
        let ample = allowedPowerSlope(headroomW: 15, batteryHealth: 1.0, batteryLevel: 1.0)
        let tight = allowedPowerSlope(headroomW: 0, batteryHealth: 1.0, batteryLevel: 1.0)
        let aged  = allowedPowerSlope(headroomW: 15, batteryHealth: 0.5, batteryLevel: 1.0)
        let low   = allowedPowerSlope(headroomW: 15, batteryHealth: 1.0, batteryLevel: 0.2)
        runTest("坡度：健康+富余 > 紧余量/老化/低电量（动态，非写死）") {
            XCTAssertGreaterThan(ample, tight)
            XCTAssertGreaterThan(ample, aged)
            XCTAssertGreaterThan(ample, low)
        }
        // Clamping: negative headroom treated as 0; >15W capped at full factor.
        runTest("坡度：负余量按 0 处理，>15W 封顶") {
            XCTAssertEqual(allowedPowerSlope(headroomW: -5, batteryHealth: 1, batteryLevel: 1),
                           allowedPowerSlope(headroomW: 0, batteryHealth: 1, batteryLevel: 1))
            XCTAssertEqual(allowedPowerSlope(headroomW: 99, batteryHealth: 1, batteryLevel: 1),
                           allowedPowerSlope(headroomW: 15, batteryHealth: 1, batteryLevel: 1))
        }
        // Monotonic in each runtime factor.
        runTest("坡度：各因子单调不减") {
            XCTAssertLessThanOrEqual(
                allowedPowerSlope(headroomW: 5, batteryHealth: 0.6, batteryLevel: 0.6),
                allowedPowerSlope(headroomW: 10, batteryHealth: 0.6, batteryLevel: 0.6))
            XCTAssertLessThanOrEqual(
                allowedPowerSlope(headroomW: 5, batteryHealth: 0.5, batteryLevel: 0.8),
                allowedPowerSlope(headroomW: 5, batteryHealth: 0.9, batteryLevel: 0.8))
            XCTAssertLessThanOrEqual(
                allowedPowerSlope(headroomW: 5, batteryHealth: 0.8, batteryLevel: 0.4),
                allowedPowerSlope(headroomW: 5, batteryHealth: 0.8, batteryLevel: 0.9))
        }
        // powerRestoreInterval: steep slope lengthens, gentle shortens; clamp [2,20].
        runTest("间隔：陡坡 > 缓坡；紧余量放大；夹在 [2,20]") {
            let steep = powerRestoreInterval(currentPowerW: 10, chargerWatts: 65,
                                             batteryHealth: 1, batteryLevel: 1, measuredSlope: 20)
            let gentle = powerRestoreInterval(currentPowerW: 10, chargerWatts: 65,
                                              batteryHealth: 1, batteryLevel: 1, measuredSlope: 0.1)
            XCTAssertGreaterThan(steep, gentle)
            let tightHeadroom = powerRestoreInterval(currentPowerW: 60, chargerWatts: 65,
                                                     batteryHealth: 1, batteryLevel: 1, measuredSlope: 0)
            let looseHeadroom = powerRestoreInterval(currentPowerW: 10, chargerWatts: 65,
                                                     batteryHealth: 1, batteryLevel: 1, measuredSlope: 0)
            XCTAssertGreaterThanOrEqual(tightHeadroom, looseHeadroom)
            XCTAssertGreaterThanOrEqual(gentle, 2)
            XCTAssertLessThanOrEqual(steep, 20)
        }
        // Degraded fallback: zero headroom + steep slope caps at the 20s ceiling.
        runTest("间隔：零余量+陡坡 → 上限 20s") {
            let worst = powerRestoreInterval(currentPowerW: 65, chargerWatts: 65,
                                             batteryHealth: 0.3, batteryLevel: 0.1, measuredSlope: 99)
            XCTAssertEqual(worst, 20)
        }

        // MARK: - Restorable pending record (v0.2.8, BUG-010)

        func item(_ path: String, _ category: AppCategory, label: String? = nil) -> AppItem {
            AppItem(name: "Test", bundleIdentifier: nil, path: path,
                    processName: "Test", isSelected: true, isSystemApp: false,
                    category: category, serviceLabel: label)
        }

        runTest("待恢复：.app bundle 恒可恢复（无需在列表中）") {
            XCTAssertTrue(isRestorablePath("/Applications/TestApp.app", in: []))
            XCTAssertTrue(isRestorablePath(
                "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app", in: []),
                "helper bundle 同样由 NSWorkspace 打开")
        }

        runTest("待恢复：launchAgent / service 在列表中可恢复") {
            let agent = item(NSHomeDirectory() + "/Library/LaunchAgents/x.plist", .launchAgent, label: "com.test.x")
            let service = item("/opt/homebrew/opt/colima", .service, label: "homebrew.mxcl.colima")
            let apps = [agent, service]
            XCTAssertTrue(isRestorablePath(agent.path, in: apps))
            XCTAssertTrue(isRestorablePath(service.path, in: apps))
        }

        runTest("待恢复：系统守护进程不可恢复（BUG-010 幽灵记录）") {
            XCTAssertFalse(isRestorablePath("/usr/libexec/GamePolicyAgent", in: []),
                           "无任何恢复策略，必须清除而不是永久 pending")
        }

        runTest("待恢复：不在列表的 service / custom 路径不可恢复") {
            let service = item("/opt/homebrew/opt/colima", .service, label: "homebrew.mxcl.colima")
            XCTAssertFalse(isRestorablePath(service.path, in: []),
                           "路径不在扫描结果时无法定位服务，视为不可恢复")
            let custom = item("/usr/local/bin/mytool", .custom)
            XCTAssertFalse(isRestorablePath(custom.path, in: [custom]),
                           "custom 类别没有恢复策略")
        }
    }
}
