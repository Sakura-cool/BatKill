//  ChargerPowerProbe.swift
//  BatKill
//
//  Samples the charger's power profile for the status-bar popover (v0.2.7
//  CHANGE-085/086/087, AC-701~AC-704): how much power the charger is actually
//  delivering into the Mac (`SystemPowerIn`) versus its rated wattage
//  (`AdapterDetails.Watts`), displayed as "52.9W / 65W".
//
//  Sampling policy (no background work):
//    - Sampling runs ONLY while the popover is open on AC power. The view
//      starts it on appear (and when AC returns) and `MenuBarManager` stops it
//      when the panel is destroyed; on battery it is never started.
//    - While running it re-samples every `sampleInterval` (1s, CHANGE-087) so
//      the number tracks the real-time load instead of freezing on the value
//      read at open time.
//    - `stop()` invalidates the cycle via a generation token, so a closed
//      panel never keeps sampling or writes back a stale value.
//
//  Zero external dependencies (Foundation + Combine + the existing IOKit
//  reader), mirroring PowerLoadReader / BatteryMonitor.

import Combine
import Foundation

/// One charger power sample: delivered input vs the charger's rated wattage.
/// Both sides are optional because IOKit reports nothing usable for a moment
/// after each plug-in (`SystemPowerIn` reads 0, `AdapterDetails` may still be
/// absent) — such a value is stored as nil so the UI can show a "-"
/// placeholder instead of a misleading "0W" (CHANGE-086).
struct ChargerPowerReading: Equatable {
    /// Power the charger is currently delivering into the Mac, in watts.
    /// nil when no real-time sample is available yet.
    let inputWatts: Double?

    /// The charger's rated wattage, nil when it has not been identified yet.
    let ratedWatts: Double?

    /// Nothing sampled yet — the AC row shows "- / -" until the first value.
    static let unknown = ChargerPowerReading(inputWatts: nil, ratedWatts: nil)
}

/// Pure formatting rules for the charger power display (unit-tested).
enum ChargerPowerFormat {
    /// Placeholder for a value that has not been sampled / identified yet.
    static let placeholder = "-"

    /// Anything below 0.01W would render as "0.00W", which reads as "no power";
    /// such a reading means "not ready yet", so it becomes the placeholder
    /// (CHANGE-094).
    static let minimumVisibleWatts = 0.01

    /// Delivered (real-time) input power with **0.01 W precision**: always two
    /// decimals, e.g. "26.94W", "30.00W" (CHANGE-088). nil or a non-positive
    /// value becomes the "-" placeholder: a 0 W reading means "not available
    /// yet", not "the charger delivers nothing".
    static func delivered(_ value: Double?) -> String {
        guard let value, value > 0 else { return placeholder }
        return String(format: "%.2fW", value)
    }

    /// Rated (nameplate) wattage: at most one decimal with a trailing ".0"
    /// dropped, so integer ratings read as "65W" rather than "65.00W".
    static func rated(_ value: Double?) -> String {
        guard let value, value > 0 else { return placeholder }
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return "\(Int(rounded))W"
        }
        return String(format: "%.1fW", rounded)
    }

    /// Always "delivered / rated" with "-" placeholders, e.g. "26.94W / 65W",
    /// "- / 65W" (power not sampled yet), "26.94W / -" (charger unknown).
    static func text(for reading: ChargerPowerReading) -> String {
        "\(delivered(reading.inputWatts)) / \(rated(reading.ratedWatts))"
    }
}

/// Samples the charger power profile for the popover and publishes the
/// reading. Instantiated once by `AppDelegate` and injected into
/// `PopoverView`; the popover's lifetime drives `start()` / `stop()`.
final class ChargerPowerProbe: ObservableObject {
    /// Schedules `work` to run after `delay` seconds. Injectable so tests can
    /// capture the delay and fire the callbacks manually.
    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    /// Latest sample; nil while on battery power (nothing to show there).
    @Published private(set) var reading: ChargerPowerReading?

    /// Total power of all attached chargers, in watts (CHANGE-105). The
    /// popover's "low charger power" hint is judged on this instead of the
    /// single adapter's rating, so several adapters add up. Cleared on stop.
    @Published private(set) var totalWatts: Double?

    /// Re-sample cadence while the popover is open on AC (AC-702, CHANGE-087).
    static let sampleInterval: TimeInterval = 1

    private let reader: PowerProfileReading
    private let interval: TimeInterval
    private let scheduler: Scheduler

    /// Incremented by every `start()` / `stop()`; a queued tick whose token no
    /// longer matches is dropped (cancellation without work items).
    private var generation = 0

    /// Samples taken in the current cycle, used by the (dev-only) debug log to
    /// make the 1s cadence verifiable: `#3 +2.0s 27W / 65W`.
    private var sampleCount = 0

    /// Start of the current cycle, for the elapsed-time tag in that log line.
    private var cycleStartedAt = Date()

    /// Whether a sampling cycle is currently running, so `stop()` is
    /// idempotent (it is called from both `onDisappear` and the panel's close
    /// hook) and does not log twice.
    private var isRunning = false

    init(
        reader: PowerProfileReading = PowerLoadReader(),
        interval: TimeInterval = ChargerPowerProbe.sampleInterval,
        scheduler: @escaping Scheduler = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    ) {
        self.reader = reader
        self.interval = interval
        self.scheduler = scheduler
    }

    /// Samples immediately, then re-samples every `interval` until `stop()`.
    /// Calling it again (popover reopened, or AC re-connected while open)
    /// restarts the cycle and invalidates the previous chain.
    func start() {
        generation += 1
        let token = generation
        isRunning = true
        sampleCount = 0
        cycleStartedAt = Date()
        sample()
        scheduleNext(token)
    }

    /// Stops sampling: drops the queued tick and clears the display. Idempotent
    /// (both `onDisappear` and `MenuBarManager.onPopoverClose` call it).
    func stop() {
        let wasRunning = isRunning
        isRunning = false
        generation += 1
        reading = nil
        totalWatts = nil
        if wasRunning {
            debugLog("[ChargerPowerProbe] 停止采样（面板关闭或电池供电，共 \(sampleCount) 次）")
        }
        sampleCount = 0
    }

    /// Reads one sample. On battery power nothing is read and the reading is
    /// cleared; on AC power a reading is always published (with "-"
    /// placeholders when IOKit has no usable value yet), so the row never
    /// shows a misleading 0 W.
    func sample() {
        sampleCount += 1
        guard reader.isExternalConnected() else {
            reading = nil
            totalWatts = nil
            logSample("电池供电，暂停采样")
            return
        }
        let sample = ChargerPowerReading(
            inputWatts: usable(reader.currentPowerWatts()),
            ratedWatts: usable(reader.chargerWatts())
        )
        reading = sample
        totalWatts = reader.totalInputWatts()
        logSample(ChargerPowerFormat.text(for: sample))
    }

    /// Queues the next tick of the same cycle.
    private func scheduleNext(_ token: Int) {
        scheduler(interval) { [weak self] in
            guard let self, self.generation == token else { return }
            self.sample()
            self.scheduleNext(token)
        }
    }

    /// Normalises IOKit values: nil / below the 0.01W display precision means
    /// "not available yet". `SystemPowerIn` reads 0 — sometimes a few
    /// milliwatts — for up to ~30s after each plug-in and `AdapterDetails` can
    /// lag behind the plug event (CHANGE-086, CHANGE-094), so anything that
    /// would render as "0.00W" must show the "-" placeholder instead.
    private func usable(_ value: Double?) -> Double? {
        guard let value, value >= ChargerPowerFormat.minimumVisibleWatts else { return nil }
        return value
    }

    /// Dev-only debug line for every sample, tagged with the sample index and
    /// elapsed seconds since the panel opened so the 1s cadence can be checked
    /// directly: `#3 +2.0s 27W / 65W` (compiled out in release builds).
    private func logSample(_ text: String) {
        let elapsed = Date().timeIntervalSince(cycleStartedAt)
        debugLog(String(format: "[ChargerPowerProbe] #%d +%.1fs %@", sampleCount, elapsed, text))
    }
}
