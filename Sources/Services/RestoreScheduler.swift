//  RestoreScheduler.swift
//  BatKill
//
//  v0.2.6 "恢复与启动约束" (REQ-018): sequential restore scheduler, progress /
//  gating state model, and the state-aware notification rewrite. Split out of
//  ProcessKiller.swift to keep that file under the SwiftLint file-length gate
//  (the project explicitly expects large files to be split, per .swiftlint.yml).
//
//  This file adds:
//    - `RestorePhase` / `RestoreGateState` / `RestoreNotificationMode` models
//    - `restoreInterval(forCPU:)` and `isPowerContactIssue(...)` pure functions
//    - `ProcessKiller.restoreSequential(using:manual:context:completion:)`
//    - `ProcessKiller.cancelRestore()`
//    - Strategy-grouped kill notification + mode-aware restore notification
//
//  The v0.2.5 kill/restore semantics (suspend/graceful/force dispatch,
//  terminate path, power-queue debounce/cooldown) are unchanged.

import Cocoa
import Foundation
import UserNotifications

// MARK: - Restore Phase (v0.2.6)

/// Phases of a sequential restore run, driving the UI progress caption
/// (design-spec §2.2). `idle` = no sequence active; `waiting` = sampling CPU
/// and sleeping before the next app; `restoring` = launching the current app.
enum RestorePhase: Equatable {
    case idle
    case waiting(intervalSec: Double)
    case restoring(name: String)
}

// MARK: - Restore Gate State (v0.2.6)

/// Gate state for the automatic restore path (low-battery / contact-issue /
/// in-progress). Drives the low-battery banner in SettingsView and
/// PendingRestoreSheet. Manual restore entries bypass this gate entirely.
enum RestoreGateState: Equatable {
    case idle
    case delayedLowBattery
    case restoring
    case completed
}

/// Why the low-battery gate is held, so UI can differentiate the banner copy:
/// an initial <20% on AC (">=20% 后自动恢复") vs a pause (AC-615/617 or
/// contact-issue "暂停") which reads "自动恢复已暂停" (design-spec §6.3 / S5).
enum RestoreGateReason: Equatable {
    case lowBattery
    case paused
    /// Contact-issue "Pause restore" (AC-614): the gate is held because the
    /// user chose to pause after a loose-power warning, NOT because of low
    /// battery — so the banner must not say "电量不足" (S5 文案误用修复).
    case contactIssue
    /// The connected charger cannot cover this Mac's recommended minimum, or
    /// the restore itself drained the battery while on AC (AC-807, v0.2.8):
    /// auto-restore is held until the charger is swapped / the drain stops.
    case insufficientCharger
    /// Nothing was read at all yet (AC-808, v0.2.8): right after plugging in
    /// `SystemPowerIn` is absent, so the copy says the charger power has not
    /// been read and that the verdict waits for a reading.
    case chargerPowerUnread
    /// A reading below 5W arrived but the battery current is not known yet
    /// (AC-808, v0.2.8): still a wait, not a verdict, so the copy only says it
    /// is reading the charger power.
    case chargerPowerPending
    /// The adapter is attached but delivering ~nothing while the battery IS
    /// draining (AC-808, v0.2.8): "plugged in" does not mean "powered". Copy
    /// says the charger is not supplying, which is what the readings show.
    case chargerNotSupplying
    /// The readings never became usable within the wait budget (AC-808, v0.2.8):
    /// treated as a failure, NOT as a reason to release — releasing would
    /// restore apps while the Mac may still be running off the battery. Held
    /// until the charger is plugged in again, which re-runs the judgement.
    case chargerPowerReadFailed
}

// MARK: - Gated Restore Copy (v0.2.8, AC-806)

/// Popover explanation while the automatic restore is held by the gate.
///
/// The popover used to promise "n 个应用将在接电时恢复" even when the gate was
/// holding the restore, so the copy contradicted the actual state (nothing
/// would restore). Each reason now names itself (AC-806). Localization is
/// injected so the three branches are unit-testable without a manager.
func gatePausedExplanation(reason: RestoreGateReason,
                           count: Int,
                           translate: (String, String) -> String) -> String {
    switch reason {
    case .lowBattery:
        return translate("\(count) app(s) paused: battery below 20%",
                         "因电量低于 20%，\(count) 个应用暂停恢复")
    case .paused:
        return translate("\(count) app(s) paused: auto-restore paused",
                         "因自动恢复已暂停，\(count) 个应用暂停恢复")
    case .contactIssue:
        return translate("\(count) app(s) paused: unstable power contact",
                         "因电源接触不良，\(count) 个应用暂停恢复")
    case .insufficientCharger:
        return translate("Charger power insufficient — \(count) app(s) restore on hold",
                         "充电器功率不足，\(count) 个应用恢复暂缓")
    case .chargerPowerUnread:
        return translate("\(count) app(s) on hold: charger power not read yet",
                         "暂未读取到充电器充电功率，\(count) 个应用暂缓恢复")
    case .chargerPowerPending:
        return translate("\(count) app(s) on hold: reading charger power",
                         "正在读取充电器功率，\(count) 个应用恢复暂缓")
    case .chargerNotSupplying:
        return translate("\(count) app(s) on hold: charger not supplying power",
                         "充电器未在供电，\(count) 个应用恢复暂缓")
    case .chargerPowerReadFailed:
        return translate("\(count) app(s) paused: charger power unreadable for 90s",
                         "充电器功率读取失败，\(count) 个应用暂停恢复")
    }
}

/// Second caption line under the popover explanation: what the hold is
/// waiting for before it can decide (AC-808). Four states carry a next step:
/// the two waiting ones, the read-failure one (a 5s poll re-judges it) and
/// `.insufficientCharger` (AC-807①: swap in a stronger charger and it restores
/// by itself). The verdicts with nothing left to read — battery / user pause /
/// contact issue / not supplying — return nil so the view renders one line.
func gatePausedNextStep(reason: RestoreGateReason,
                        translate: (String, String) -> String) -> String? {
    switch reason {
    case .chargerPowerUnread:
        return translate("Waiting for a power reading before deciding",
                         "待读取到功率后再进行判定")
    case .chargerPowerPending:
        return translate("Waiting for battery current readings before deciding",
                         "待读取到电量变化信息后再进行判定")
    case .chargerPowerReadFailed:
        return translate("Judges again as soon as a usable reading returns",
                         "待重新读到可用功率后再进行判定")
    case .insufficientCharger:
        return translate("Restores automatically once the charger is strong enough",
                         "更换更大功率的充电器后将自动恢复")
    case .lowBattery, .paused, .contactIssue, .chargerNotSupplying:
        return nil
    }
}

/// Whether the reason is one of the "waiting for a usable reading" holds
/// (AC-808): the only states that may still turn into a usable reading (and
/// the only ones whose copy names what it is waiting for). The read-failure
/// state is excluded because its copy names no pending reading — it is not a
/// terminal state though: the 5s recovery poll keeps re-judging it and returns
/// to a waiting state as soon as a usable reading appears (AC-808④).
func isChargerPowerWaitReason(_ reason: RestoreGateReason) -> Bool {
    reason == .chargerPowerUnread
        || reason == .chargerPowerPending
        || reason == .chargerNotSupplying
}

/// The hold reason for the charger (AC-808), or nil when the restore may go
/// ahead. `inputWatts` is the **handshake power** (the wattage the adapter and
/// the Mac negotiated, `AdapterDetails.Watts`), NOT the live input power: the
/// live field (`SystemPowerIn`) sits at 0 through a whole session even while the
/// adapter is fine (真机 2026-12-26 23:51~23:56：握手一直 65W、实时输入 0.00W),
/// so judging on it would hold the restore forever.
///
/// - handshake missing → `.chargerPowerUnread` (nothing read yet)
/// - handshake < 5W, battery not draining → `.chargerPowerPending` (still reading)
/// - battery draining, whatever the handshake says → `.chargerNotSupplying`
///   (plug attached but the Mac is running off the battery)
/// - handshake ≥ 5W but the battery current is unknown → `.chargerPowerPending`:
///   a usable handshake alone is not enough, the drain reading is the missing
///   detail (用户口径 2026-12-27「等待观察，获取到详情后再决定」)
/// - handshake ≥ 5W and the battery is known not to be draining → nil (release)
/// The gate's power evidence: the adapters' total when it can be read, else the
/// delivering port's negotiated power (v0.2.8 CHANGE-100/102). With several
/// chargers plugged in the total is the sum of what each one negotiated
/// (`PowerDistribution.IPDInputPower`), so two adapters count together — 用户口径
/// 2026-12-27「相关判定也是根据总和进行判定」.
///
/// Both describe the same fact — the power contract PD negotiated — but they
/// come from different registry entries, and 真机 2026-12-27 出现「握手读不到但
/// 端口已协商 65W」时旧口径只能判 `.chargerPowerUnread`。端口值只在握手缺失时
/// **补位**，不覆盖握手（握手是适配器自报的额定，端口值是本机这一口谈下来的），
/// 因此用户口径 ①~⑤ 的结构不变。
func chargerPowerEvidence(totalWatts: Double?, portWatts: Double?) -> Double? {
    totalWatts ?? portWatts
}

/// What to do on AC power given the chargers' total wattage, the battery level
/// and whether the Mac is actually drawing from the battery (v0.2.8
/// CHANGE-103/104, 用户口径 2026-12-27):
/// - AC + battery draining (`notSupplying`, total power ≥5W) -> `.suspend`: the
///   adapter is attached but delivers nothing, so the Mac runs on the battery
///   while the selected apps would keep draining it — stop them exactly like a
///   battery transition, regardless of the battery level;
/// - AC + total power below 推荐×50% + battery below 20% -> `.suspend`: the Mac
///   cannot charge while running the selected apps (several chargers
///   plugged/unplugged can leave only a weak one behind);
/// - AC + supply is fine + apps were suspended earlier -> `.restore`; the
///   exception is 功率不足 + 电量 <20%, which stays suspended (branch ②);
/// - everything else -> `.none`: 电量 ≥20% 时什么都不做，弱充电器照常恢复。
/// On battery the power queue owns the decision, so this returns `.none`.
enum ChargerPowerDispatch: Equatable {
    case none
    case suspend
    case restore
}

/// Battery level below which a weak charger suspends the apps instead of just
/// being tolerated (AC-807).
let chargerInsufficiencyBatteryThreshold: Double = 20

func chargerPowerDispatch(insufficient: Bool, batteryPercent: Double,
                          onAC: Bool, suspended: Bool,
                          notSupplying: Bool = false) -> ChargerPowerDispatch {
    guard onAC else { return .none }
    // ①接电却在放电（CHANGE-104，用户口径 2026-12-27）：立刻挂起选中程序，
    // 与电量无关 —— 机器实际在用电池跑，恢复只会加重掉电；恢复只等真正供电。
    if notSupplying { return suspended ? .none : .suspend }
    // ②功率不足 + 低电量：同样挂起（同一轮只做一次，避免每 5s 重复终止）。
    if insufficient {
        guard !suspended else { return .none }
        return batteryPercent < chargerInsufficiencyBatteryThreshold ? .suspend : .none
    }
    // ③供电正常：曾挂起就恢复。
    return suspended ? .restore : .none
}

func chargerHoldReason(inputWatts: Double?, amperageMilliamps: Double?) -> RestoreGateReason? {
    if inputWatts == nil { return .chargerPowerUnread }
    if batteryIsDraining(amperageMilliamps: amperageMilliamps) { return .chargerNotSupplying }
    guard chargerPowerUnconfirmed(inputWatts: inputWatts) || amperageMilliamps == nil else {
        return nil
    }
    return .chargerPowerPending
}

// MARK: - Restore Notification Mode (v0.2.6)

/// Restore notification flavor: sequential (ordered, interval-paced) vs
/// batch (no interval, quick loop).
enum RestoreNotificationMode {
    case sequential
    case batch
}

// MARK: - Restore Interval Pure Function (v0.2.6)

/// Maps a system CPU usage percentage to a restore wait interval (seconds).
///
/// A busy system (high CPU) gets a longer interval so sequential restore does
/// not compound load spikes when relaunching many apps in a row. Pure function
/// (no side effects) so it is unit-testable; `switch` interval bounds clamp the
/// result to [2, 10].
///
/// - `..<25`: 2s, `..<50`: 4s, `..<75`: 6s, else 10s.
func restoreInterval(forCPU cpuUsage: Double) -> TimeInterval {
    switch cpuUsage {
    case ..<25:  return 2
    case ..<50:  return 4
    case ..<75:  return 6
    default:     return 10
    }
}

// MARK: - Power-Slope Restore Pacing (v0.2.6, AC-620)

/// The power-curve slope (W/s) the restore may tolerate, computed DYNAMICALLY
/// from runtime state so nothing is hard-coded per machine/battery/charger:
/// a low-power charger (small headroom), aged battery (low health), or a low
/// charge level all tighten the allowed slope, keeping the restore from
/// spiking the power curve into a battery-protection shutdown.
///
/// - Parameters:
///   - headroomW: charger headroom in watts (chargerW - currentPowerW); 0 when
///     the machine already draws more than the charger can supply.
///   - batteryHealth: 0-1, FullChargeCapacity/DesignCapacity.
///   - batteryLevel: 0-1, current charge fraction.
func allowedPowerSlope(headroomW: Double, batteryHealth: Double, batteryLevel: Double) -> Double {
    // Headroom factor 0.3-1.0: 0W headroom -> 0.3, >=15W -> 1.0 (continuous).
    let headroom = min(max(headroomW, 0), 15) / 15
    let headroomFactor = 0.3 + 0.7 * headroom
    // Health/level factors 0.5-1.0: aged battery or low charge tighten slope.
    let health = min(max(batteryHealth, 0), 1)
    let level = min(max(batteryLevel, 0), 1)
    let healthFactor = 0.5 + 0.5 * health
    let levelFactor = 0.5 + 0.5 * level
    // Baseline 2.5 W/s for a healthy, well-charged machine with ample headroom;
    // the three runtime factors scale it down (never hard-coded to a fixed wattage).
    return 2.5 * headroomFactor * healthFactor * levelFactor
}

/// The restore wait interval (seconds) for the current power state and the
/// measured power-curve slope. Longer than `restoreInterval(forCPU:)` when the
/// power state is tight (small headroom) or the slope is steep, so sequential
/// restore flattens the power curve. Pure + injectable so it is unit-testable.
///
/// - Parameters:
///   - currentPowerW: instantaneous whole-system power draw.
///   - chargerWatts: connected charger's rated wattage.
///   - batteryHealth: 0-1.
///   - batteryLevel: 0-1.
///   - measuredSlope: observed power-curve slope (W/s) since the last launch.
func powerRestoreInterval(currentPowerW: Double, chargerWatts: Double,
                          batteryHealth: Double, batteryLevel: Double,
                          measuredSlope: Double) -> TimeInterval {
    let headroom = max(0, chargerWatts - currentPowerW)
    let allowed = allowedPowerSlope(headroomW: headroom,
                                    batteryHealth: batteryHealth,
                                    batteryLevel: batteryLevel)
    // Slope ratio: measured vs allowed. Ratio >1 means the curve is steeper
    // than tolerable -> slow down. No measurable slope (first sample) = 0.
    let ratio = allowed > 0 ? measuredSlope / allowed : 2.0
    var interval: TimeInterval
    if ratio > 1.5 {
        interval = 10
    } else if ratio > 1.0 {
        interval = 6
    } else if ratio > 0.8 {
        interval = 4
    } else {
        interval = 2
    }
    // Tight headroom (charger near its limit) is itself risky even at a low
    // slope: scale up. <3W -> 2x, <8W -> 1.5x.
    let headroomConstraint = headroom < 3 ? 2.0 : (headroom < 8 ? 1.5 : 1.0)
    return min(max(interval * headroomConstraint, 2), 20)
}

// MARK: - Power Contact Issue Pure Function (v0.2.6)

/// Detects a power contact issue: whether `flipTimes` contains `>= threshold`
/// AC/battery transitions within the trailing `window` seconds ending at `now`.
///
/// Pure function (injectable clock via `now`) so it is unit-testable.
/// The AppDelegate records each `isOnBattery` transition timestamp and calls
/// this after each flip; `>= 3` flips within 10s indicates a loose power
/// connection (design-spec §6.2 / AC-614).
func isPowerContactIssue(flipTimes: [Date], now: Date = Date(),
                         window: TimeInterval = 10, threshold: Int = 3) -> Bool {
    let cutoff = now.addingTimeInterval(-window)
    let recent = flipTimes.filter { $0 >= cutoff }.count
    return recent >= threshold
}

// MARK: - Low-battery gate + drain analysis (v0.2.6, AC-601/602/615-617)

/// The auto-restore gate decision: auto-restore is delayed while on AC and the
/// battery is below 20% (AC-601); it resumes at >=20% (AC-602). Manual restore
/// bypasses this entirely (AC-608/AC-618).
func shouldDelayAutoRestore(batteryPercentage: Double) -> Bool {
    batteryPercentage < 20
}

/// Whether the connected charger is far below this Mac's recommended minimum
/// wattage (AC-807). Half of the recommendation is the line (user 口径
/// 2026-12-26): a 30W adapter on a 67W model counts, while the recommended
/// size itself and anything near it does not — the recommendation is what fast
/// charging wants, not what running the Mac needs. Unknown inputs never gate,
/// so an unreadable adapter or an unknown model can never hold the restore.
func chargerIsInsufficient(ratedWatts: Double?, recommendedWatts: Double?,
                           tolerance: Double = 0.5) -> Bool {
    guard let rated = ratedWatts, let recommended = recommendedWatts,
          rated > 0, recommended > 0 else { return false }
    return rated < recommended * tolerance
}

/// Whether the popover shows the weak-charger hint line (v0.2.8 CHANGE-105).
/// The insufficiency is judged on power only — the battery level never hides
/// it — but the hint is only useful when nothing is actually held: with the
/// gate up the copy already names the reason (CHANGE-103), and on battery the
/// restore is not running anyway.
func chargerInsufficiencyHintVisible(totalWatts: Double?, recommendedWatts: Double?,
                                     onAC: Bool, gated: Bool, pendingCount: Int) -> Bool {
    guard onAC, !gated, pendingCount > 0 else { return false }
    return chargerIsInsufficient(ratedWatts: totalWatts, recommendedWatts: recommendedWatts)
}

/// Whether the handshake power is still unknown or below the usable floor
/// (AC-808). Called with the adapter's negotiated wattage
/// (`AdapterDetails.Watts`), which is what the charger reports once it has been
/// identified — the live `SystemPowerIn` field is telemetry and reads 0.00W for
/// long stretches while the adapter is fine. A missing reading, or one below
/// 5W, means "not usable yet", NOT "insufficient charger": the copy stays
/// neutral and only switches once a usable handshake arrives.
func chargerPowerUnconfirmed(inputWatts: Double?, threshold: Double = 5) -> Bool {
    guard let input = inputWatts else { return true }
    return input < threshold
}

/// Whether the Mac is drawing from the battery (AC-808): a negative
/// instantaneous current means the attached adapter is not covering the load,
/// so "on AC" alone must not be treated as "powered". A small tolerance
/// (-50mA) absorbs sensor noise around 0. An unreadable value never claims a
/// drain.
func batteryIsDraining(amperageMilliamps: Double?, threshold: Double = -50) -> Bool {
    guard let mA = amperageMilliamps else { return false }
    return mA < threshold
}

/// The charger's output is insufficient when the battery is below 80% yet still
/// draining while on AC power — the charger cannot keep up with system
/// consumption (AC-619). Distinct from the generic "电源不足" (AC-615): this
/// names the actionable root cause and asks the user to use a larger charger.
func shouldWarnChargerPower(batteryPercentage: Double, onAC: Bool, declining: Bool) -> Bool {
    batteryPercentage < 80 && onAC && declining
}

/// Result of analyzing the battery's recent trajectory over a sliding window.
struct BatteryDeltaStatus: Equatable {
    /// True when the battery is draining while on AC (weak charger / high
    /// consumption) -- a decline from the oldest snapshot to the newest.
    let declining: Bool
    /// True when the battery dropped >=5 percentage points within 10s (AC-616).
    let rapidDecline: Bool
}

/// Analyzes a sliding window of battery snapshots (already trimmed to 10s).
/// `onAC` means the Mac is on AC power; drain only matters there (on battery,
/// natural drain is expected and not flagged). Faithful to the AppDelegate
/// handler: declining = onAC && oldest > newest; rapid = span<=10s && delta<=-5.
func analyzeBatteryDelta(snapshots: [(time: Date, pct: Double)],
                         now: Date, onAC: Bool) -> BatteryDeltaStatus {
    guard onAC, let first = snapshots.first, let last = snapshots.last,
          first.pct > last.pct else {
        return BatteryDeltaStatus(declining: false, rapidDecline: false)
    }
    let delta = last.pct - first.pct
    let span = now.timeIntervalSince(first.time)
    return BatteryDeltaStatus(declining: true,
                              rapidDecline: span <= 10 && delta <= -5)
}

// MARK: - Ordered restore path union (v0.2.6, AC-603)

/// Order-preserving union of the killed (relaunch) and suspended (resume) ID
/// lists, keeping the first occurrence of each ID. `Array(Set(...))` would
/// destroy the stable "待恢复列表原顺序" contract (design-spec §1.3 / AC-603):
/// sequential restore must visit apps in the pending list's original order.
func orderedRestorePaths(_ killed: [String], _ suspended: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for path in killed + suspended where seen.insert(path).inserted {
        result.append(path)
    }
    return result
}

// MARK: - Restorable pending record (v0.2.8, BUG-010)

/// Whether a pending-restore record can actually be restored.
///
/// Mirrors the three strategies inside `restoreSingleApp`: an `.app` bundle is
/// relaunched via `NSWorkspace`, and a launch agent / service is relaunched
/// through `launchctl` / brew. Anything else -- a system daemon that lives
/// outside the scanned directories (`/usr/libexec/GamePolicyAgent`), or a stale
/// helper path from an older app version -- has no strategy and returns `nil`
/// forever. Such records must be cleared instead of staying pending (BUG-010),
/// while genuinely restorable records keep their pending slot so a transient
/// failure can be retried (AC-803).
func isRestorablePath(_ appId: String, in apps: [AppItem]) -> Bool {
    if appId.hasSuffix(".app") { return true }
    guard let app = apps.first(where: { $0.id == appId }) else { return false }
    return app.category == .launchAgent || app.category == .service
}

// MARK: - Kill notification grouping (v0.2.6, AC-609)

/// Grouped app names by pause strategy, used to compose a state-aware kill
/// notification (each app in exactly one group).
struct KillNotificationGroups: Equatable {
    let suspended: [String]
    let graceful: [String]
    let force: [String]
    let failed: [String]
}

/// Partitions killed apps by `suspendStrategy` (success) or failure, with
/// non-empty groups only -- the notification body lists each group on its own
/// line instead of a flat "已停止: list" (AC-609).
func groupKillNotifications(apps: [AppItem],
                            results: [String: Bool]) -> KillNotificationGroups {
    var suspended: [String] = []
    var graceful: [String] = []
    var force: [String] = []
    var failed: [String] = []
    for app in apps {
        guard let success = results[app.name] else { continue }
        if success {
            switch app.suspendStrategy {
            case .suspend:  suspended.append(app.name)
            case .graceful: graceful.append(app.name)
            case .force:    force.append(app.name)
            }
        } else {
            failed.append(app.name)
        }
    }
    return KillNotificationGroups(suspended: suspended, graceful: graceful,
                                  force: force, failed: failed)
}

// MARK: - Restore Test Hooks (v0.2.6)

/// Injectable dependencies for `restoreSequential`, used only by unit tests to
/// drive deterministic cancellation / pacing without real CPU sampling or
/// thread sleeps. Production callers use the default (real) hooks.
struct RestoreTestHooks {
    /// Overrides CPU sampling; `nil` uses the real `SystemLoadReader`.
    var loadSampler: (() -> Double)?
    /// Overrides power sampling; `nil` uses the real `PowerLoadReader`.
    var powerSampler: (() -> PowerSample)?
    /// Wait between apps; defaults to a real `Thread.sleep`.
    var sleep: (TimeInterval) -> Void
    /// Suppress the completion notification. Unit tests cannot post real
    /// `UserNotifications` (the test binary has no app bundle / notification
    /// context), so tests that complete a sequence set this to avoid the
    /// `UNUserNotificationCenter.current()` trap. Production defaults to `false`.
    var suppressCompletionNotification: Bool

    init(loadSampler: (() -> Double)? = nil,
         powerSampler: (() -> PowerSample)? = nil,
         sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
         suppressCompletionNotification: Bool = false) {
        self.loadSampler = loadSampler
        self.powerSampler = powerSampler
        self.sleep = sleep
        self.suppressCompletionNotification = suppressCompletionNotification
    }
}

/// Snapshot of the power profile used by slope-aware restore pacing (AC-620):
/// instantaneous whole-system power, charger wattage, battery health and level.
/// Produced by `PowerLoadReader` (or injected in tests).
struct PowerSample {
    let power: Double      // whole-system power draw, W
    let charger: Double    // connected charger rated wattage, W
    let health: Double     // battery health 0-1 (FullCharge/Design)
    let level: Double      // battery charge level 0-1
}

// MARK: - ProcessKiller: Restore Scheduler (v0.2.6)

extension ProcessKiller {

    /// Reads a power-profile snapshot, degrading gracefully (0W / 0 charger /
    /// health 1 / level 1) when the AppleSmartBattery registry is unavailable.
    private static func samplePower(_ reader: PowerLoadReader) -> PowerSample {
        PowerSample(
            power: reader.currentPowerWatts() ?? 0,
            charger: reader.chargerWatts() ?? 0,
            health: reader.batteryHealth() ?? 1,
            level: reader.batteryLevel() ?? 1)
    }

    /// Restores ALL pending apps one at a time, ordered, paced by system load.
    ///
    /// Serves BOTH the automatic path (AC power detected, AppDelegate) and the
    /// manual "Restore Sequentially" button (AC-606). Each app after the first
    /// is preceded by a CPU-usage sample (`SystemLoadReader`) and a
    /// `restoreInterval(forCPU:)` sleep so the restore does not compound load
    /// spikes (tech-solution §4).
    ///
    /// Cancellation: `cancelRestore()` sets `restoreCancelled`; the loop breaks
    /// at the next iteration and leaves un-restored apps in the pending list
    /// (AC-612/AC-613). Restored apps are cleared from both lists.
    ///
    /// - Parameters:
    ///   - apps: Full app list used to resolve display names / PIDs.
    ///   - manual: Whether this is a manual entry (ignores auto gate/pause).
    ///   - context: Structured logging context.
    ///   - testHooks: Injectable test dependencies (defaults to real hooks).
    ///   - completion: Called on the main thread when the sequence finishes
    ///     (completes, is cancelled, or is superseded by a newer run).
    func restoreSequential(using apps: [AppItem], manual: Bool = true,
                           context: LogContext? = nil,
                           testHooks: RestoreTestHooks = RestoreTestHooks(),
                           completion: (() -> Void)? = nil) {
        // S4: one restore sequence at a time. A concurrent start (e.g. after a
        // cancel that unlocked the UI before the loop exited) is rejected
        // rather than overlapping the in-flight loop and double-launching apps.
        guard !isRestoring else {
            logger("restoreSequential: 恢复已在进行，忽略重复启动")
            completion?()
            return
        }
        let ctx = context ?? LogContext(name: "restoreSequential")
        // Union of killed apps (relaunch) and suspended apps (SIGCONT resume),
        // preserving the pending list's order for a stable, ordered sequence.
        let paths = orderedRestorePaths(killedRestorePaths, suspendedPaths)
        guard !paths.isEmpty else {
            ctx.log("没有需要恢复的应用")
            DispatchQueue.main.async { completion?() }
            return
        }
        ctx.log("开始依次恢复 \(paths.count) 个应用")

        manualRestoreOverride = manual
        restoreCancelled = false
        let session = restoreSession + 1
        restoreSession = session
        isRestoring = true
        // Preserve a held low-battery gate (S3): a manual restore must not
        // clear the auto-resume contract. Only set .restoring when no gate is
        // held; the completion keeps `.delayedLowBattery` intact below.
        if restoreGateState != .delayedLowBattery {
            restoreGateState = .restoring
        }
        restoreTotal = paths.count
        restoreDone = 0

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let loadReader = SystemLoadReader()
            let powerReader = PowerLoadReader()
            var restoredIds: [String] = []
            // Slope (W/s) measured for the previous launch, used to pace the
            // next one (AC-620). 0 on the first step (no prior sample).
            var lastSlope: Double = 0

            for (i, appId) in paths.enumerated() {
                // Snapshot the cancellation flag once per iteration. It is
                // written on the main thread (`cancelRestore`/`killSelected`)
                // and read here on the background queue; `Bool` is word-size
                // aligned so single-byte reads are atomic on arm64/x86_64, but
                // we avoid repeatedly re-reading a cross-thread value.
                let cancelled = self.restoreCancelled
                // Cancellation, or a newer sequence superseding this one, stops
                // the loop and leaves the remaining apps pending (S4). The
                // session check makes a stale loop (UI already unlocked on
                // cancel) exit instead of launching apps alongside a newer run.
                if cancelled || self.restoreSession != session {
                    ctx.log("依次恢复被取消，保留剩余 \(paths.count - i) 个未恢复项")
                    break
                }

                // First app restores immediately; later apps are paced by the
                // more conservative of CPU load and the power-curve slope.
                if i > 0 {
                    let cpu = testHooks.loadSampler?() ?? loadReader.currentUsage()
                    let cpuInterval = restoreInterval(forCPU: cpu)
                    // AC-620: power-slope pacing — a steep curve or tight charger
                    // headroom (low wattage / aged battery / low charge) lengthens
                    // the wait so the restore never spikes the power curve into a
                    // battery-protection shutdown.
                    let ps = testHooks.powerSampler?() ?? Self.samplePower(powerReader)
                    let powerInterval = powerRestoreInterval(
                        currentPowerW: ps.power, chargerWatts: ps.charger,
                        batteryHealth: ps.health, batteryLevel: ps.level,
                        measuredSlope: lastSlope)
                    let interval = max(cpuInterval, powerInterval)
                    let nextName = self.displayName(for: appId, using: apps)
                    DispatchQueue.main.async {
                        self.restorePhase = .waiting(intervalSec: interval)
                        self.nextRestoreName = nextName
                    }
                    ctx.log("等待 \(Int(interval))s 再恢复下一个（CPU \(Int(cpu))%，功耗坡度 \(Int(lastSlope * 100))mW/s，余量 \(Int(ps.charger - ps.power))W）")
                    testHooks.sleep(interval)
                }

                // Power-curve slope measurement around the launch: sample before
                // and after, so the observed dW/dt feeds the NEXT interval.
                let pBefore = testHooks.powerSampler?() ?? Self.samplePower(powerReader)
                let tBefore = Date()
                let name = self.displayName(for: appId, using: apps)
                DispatchQueue.main.async {
                    self.restorePhase = .restoring(name: name)
                    self.nextRestoreName = name
                }
                let restoreCtx = ctx.child("restoreSingle")
                if let restoredName = self.restoreSingleApp(appId, using: apps) {
                    restoredIds.append(appId)
                    restoreCtx.log("恢复 \(restoredName) 成功")
                    // Dynamic badge/pending count (真机反馈): drop the restored
                    // app from the pending sets per-app so the menu-bar badge
                    // decreases DURING the restore, not only at sequence end.
                    DispatchQueue.main.async {
                        self.removePending(appId)
                    }
                } else {
                    restoreCtx.log("恢复 \(appId) 失败")
                    if !isRestorablePath(appId, in: apps) {
                        // BUG-010: a record with no restore strategy can never
                        // succeed -- clear it so the badge can reach zero and the
                        // sequence stops retrying it on every refresh.
                        restoreCtx.log("清除不可恢复记录: \(appId)")
                        DispatchQueue.main.async { self.clearUnrestorablePath(appId) }
                    }
                }
                let pAfter = testHooks.powerSampler?() ?? Self.samplePower(powerReader)
                let dt = Date().timeIntervalSince(tBefore)
                lastSlope = dt > 0 ? (pAfter.power - pBefore.power) / dt : 0
                DispatchQueue.main.async {
                    self.restoreDone = i + 1
                }
            }

            ctx.complete(success: true, extra: "\(restoredIds.count)/\(paths.count) 成功")

            DispatchQueue.main.async {
                if !restoredIds.isEmpty {
                    // Clear restored ids from both the relaunch and resume sets.
                    var remainingKilled = self.killedRestorePaths
                    remainingKilled.removeAll { restoredIds.contains($0) }
                    self.killedRestorePaths = remainingKilled
                    var remainingSuspended = self.suspendedPaths
                    remainingSuspended.removeAll { restoredIds.contains($0) }
                    self.suspendedPaths = remainingSuspended
                }
                // A stale sequence (superseded by a newer start) must not clobber
                // the newer run's state; its list cleanup above is still applied.
                guard self.restoreSession == session else {
                    completion?()
                    return
                }
                self.restoreCount += restoredIds.count
                let wasCancelled = self.restoreCancelled
                self.restoreCancelled = false
                self.manualRestoreOverride = false
                self.isRestoring = false
                self.restorePhase = .idle
                self.nextRestoreName = nil
                // Preserve an externally-set low-battery gate (AC-617) so a
                // sequence completion does not clear the "auto-restore paused"
                // banner that the battery-percentage handler set mid-sequence.
                if self.restoreGateState != .delayedLowBattery {
                    self.restoreGateState = (wasCancelled || restoredIds.isEmpty) ? .idle : .completed
                }
                self.restoreTotal = 0
                self.restoreDone = 0
                if !restoredIds.isEmpty && !wasCancelled && !testHooks.suppressCompletionNotification {
                    self.postRestoreNotification(mode: .sequential, count: restoredIds.count)
                }
                completion?()
            }
        }
    }

    /// Cancels the in-flight restore sequence.
    ///
    /// Sets `restoreCancelled` (checked each loop iteration); the loop breaks
    /// and leaves un-restored apps in the pending list. Resets `isRestoring` and
    /// `restorePhase` on the main thread so the UI unlocks promptly (AC-612/613).
    ///
    /// Called by AppDelegate when the user stops selected apps or unplugs power
    /// while a restore is running. Idempotent and safe when no restore is
    /// active. The main-thread reset is session-guarded so it can never clobber
    /// a restore that started after the cancel request.
    func cancelRestore() {
        guard !restoreCancelled else { return }
        restoreCancelled = true
        let session = restoreSession
        logger("cancelRestore: 请求中断恢复序列")
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.restoreSession == session else { return }
            self.isRestoring = false
            self.restorePhase = .idle
        }
    }

    // MARK: - Notifications (v0.2.6)

    /// Posts a user notification summarizing which apps were killed, grouped by
    /// the per-app suspend strategy (suspend / graceful / force), plus any that
    /// failed. Each app is assigned to exactly one group by its
    /// `suspendStrategy`; empty groups are omitted (design-spec §5.1 / AC-609).
    func postKillNotification(apps: [AppItem], results: [String: Bool]) {
        let groups = groupKillNotifications(apps: apps, results: results)

        var bodyParts: [String] = []
        if !groups.suspended.isEmpty {
            bodyParts.append(loc("Suspended: %@", "已挂起：%@", groups.suspended.joined(separator: ", ")))
        }
        if !groups.graceful.isEmpty {
            bodyParts.append(loc("Gracefully quit: %@", "已优雅退出：%@", groups.graceful.joined(separator: ", ")))
        }
        if !groups.force.isEmpty {
            bodyParts.append(loc("Force quit: %@", "已强制退出：%@", groups.force.joined(separator: ", ")))
        }
        if !groups.failed.isEmpty {
            bodyParts.append(loc("Failed: %@", "失败：%@", groups.failed.joined(separator: ", ")))
        }
        let body = bodyParts.joined(separator: "\n")
        guard !body.isEmpty else { return }

        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "BatKill"
        content.body = body
        content.sound = .default

        center.add(UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        ))
    }

    /// Posts a completion notification for a sequential or batch restore,
    /// differentiated by mode (design-spec §5.2 / AC-610).
    func postRestoreNotification(mode: RestoreNotificationMode, count: Int) {
        guard count > 0 else { return }
        let body: String
        switch mode {
        case .sequential:
            body = loc("Sequential restore complete: restored %d", "依次恢复完成：已恢复 %d 个", count)
        case .batch:
            body = loc("Bulk restore complete: restored %d", "批量恢复完成：已恢复 %d 个", count)
        }

        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "BatKill"
        content.body = body
        content.sound = .default

        center.add(UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        ))
    }

    /// Posts a user notification listing the names of apps restored (single /
    /// selective restore paths). Retained for v0.2.5 semantics of
    /// `restorePendingSingle` and `restoreSelected`.
    func postRestoreNotification(names: [String]) {
        guard !names.isEmpty else { return }
        let center = UNUserNotificationCenter.current()

        let content = UNMutableNotificationContent()
        content.title = "BatKill"
        content.body = loc("✅ Restored on AC:", "✅ 已恢复:") + " " + names.joined(separator: ", ")
        content.sound = .default

        center.add(UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        ))
    }
}
