//  ChargerPowerProbe.swift
//  BatKill
//
//  Samples the charger's power profile for the status-bar popover (v0.2.7
//  CHANGE-085, AC-701~AC-704): how much power the charger is actually
//  delivering into the Mac (`SystemPowerIn`) versus its rated wattage
//  (`AdapterDetails.Watts`), displayed as "30W / 65W".
//
//  Sampling policy (no polling timer):
//    - `start()` samples immediately, so the popover shows a value on its
//      first frame, then schedules ONE refresh `refreshDelay` (5s) later so
//      the number settles to the latest real-time reading.
//    - `stop()` invalidates any queued refresh via a generation token, so a
//      closed panel (or a switch to battery power) never writes back a stale
//      value.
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

    /// Renders a known wattage with at most one decimal place, dropping a
    /// trailing ".0" so integer values read as "30W" rather than "30.0W".
    /// nil or non-positive values become the "-" placeholder: a 0 W reading
    /// means "not available yet", not "the charger delivers nothing".
    static func watts(_ value: Double?) -> String {
        guard let value, value > 0 else { return placeholder }
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return "\(Int(rounded))W"
        }
        return String(format: "%.1fW", rounded)
    }

    /// Always "delivered / rated" with "-" placeholders, e.g. "52.9W / 65W",
    /// "- / 65W" (power not sampled yet), "52.9W / -" (charger unknown).
    static func text(for reading: ChargerPowerReading) -> String {
        "\(watts(reading.inputWatts)) / \(watts(reading.ratedWatts))"
    }
}

/// Samples the charger power profile for the popover and publishes the
/// reading. Instantiated once by `AppDelegate` and injected into
/// `PopoverView`; the view drives `start()` / `stop()` from its lifetime.
final class ChargerPowerProbe: ObservableObject {
    /// Schedules `work` to run after `delay` seconds. Injectable so tests can
    /// capture the delay and fire the callback manually.
    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    /// Latest sample; nil only while on battery power (nothing to show there).
    @Published private(set) var reading: ChargerPowerReading?

    /// Delay before the single follow-up refresh (AC-702).
    static let refreshDelay: TimeInterval = 5

    private let reader: PowerProfileReading
    private let refreshDelay: TimeInterval
    private let scheduler: Scheduler

    /// Incremented by every `start()` / `stop()`; a queued refresh whose token
    /// no longer matches is dropped (cancellation without work items).
    private var generation = 0

    init(
        reader: PowerProfileReading = PowerLoadReader(),
        refreshDelay: TimeInterval = ChargerPowerProbe.refreshDelay,
        scheduler: @escaping Scheduler = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    ) {
        self.reader = reader
        self.refreshDelay = refreshDelay
        self.scheduler = scheduler
    }

    /// Samples now and schedules one refresh after `refreshDelay`.
    /// Calling it again (e.g. popover reopened, or AC re-connected) restarts
    /// the cycle and invalidates any previously queued refresh.
    func start() {
        generation += 1
        let token = generation
        sample()
        scheduler(refreshDelay) { [weak self] in
            guard let self, self.generation == token else { return }
            self.sample()
        }
    }

    /// Stops sampling: drops any queued refresh and clears the display.
    func stop() {
        generation += 1
        reading = nil
    }

    /// Reads one sample. On battery power the reading is cleared; on AC power
    /// a reading is always published (with "-" placeholders when IOKit has no
    /// usable value yet), so the row never shows a misleading 0 W.
    func sample() {
        guard reader.isExternalConnected() else {
            reading = nil
            debugLog("[ChargerPowerProbe] 电池供电，不采样")
            return
        }
        let sample = ChargerPowerReading(
            inputWatts: usable(reader.currentPowerWatts()),
            ratedWatts: usable(reader.chargerWatts())
        )
        reading = sample
        debugLog("[ChargerPowerProbe] \(ChargerPowerFormat.text(for: sample))")
    }

    /// Normalises IOKit values: nil / non-positive means "not available yet".
    /// `SystemPowerIn` reads 0 for a moment after each plug-in and
    /// `AdapterDetails` can lag behind the plug event (CHANGE-086).
    private func usable(_ value: Double?) -> Double? {
        guard let value, value > 0 else { return nil }
        return value
    }
}
