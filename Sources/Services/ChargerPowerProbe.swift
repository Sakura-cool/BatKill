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
struct ChargerPowerReading: Equatable {
    /// Power the charger is currently delivering into the Mac, in watts.
    let inputWatts: Double

    /// The charger's rated wattage, nil when unavailable (e.g. battery power).
    let ratedWatts: Double?

    /// Delivered / rated ratio (0...n). nil when the rated value is unknown.
    var ratio: Double? {
        guard let ratedWatts, ratedWatts > 0 else { return nil }
        return inputWatts / ratedWatts
    }
}

/// Pure formatting rules for the charger power display (unit-tested).
enum ChargerPowerFormat {
    /// Renders watts with at most one decimal place, dropping a trailing
    /// ".0" so integer values read as "30W" rather than "30.0W".
    static func watts(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return "\(Int(rounded))W"
        }
        return String(format: "%.1fW", rounded)
    }

    /// "30W / 65W" when the rated wattage is known, otherwise just "30W".
    static func text(for reading: ChargerPowerReading) -> String {
        let delivered = watts(reading.inputWatts)
        guard let rated = reading.ratedWatts, rated > 0 else { return delivered }
        return "\(delivered) / \(watts(rated))"
    }
}

/// Samples the charger power profile for the popover and publishes the
/// reading. Instantiated once by `AppDelegate` and injected into
/// `PopoverView`; the view drives `start()` / `stop()` from its lifetime.
final class ChargerPowerProbe: ObservableObject {
    /// Schedules `work` to run after `delay` seconds. Injectable so tests can
    /// capture the delay and fire the callback manually.
    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    /// Latest sample; nil while on battery or when the profile is unreadable.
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

    /// Reads one sample. On battery power (or an unreadable profile) the
    /// reading is cleared instead of showing a stale/zero value.
    func sample() {
        guard reader.isExternalConnected(), let inputWatts = reader.currentPowerWatts() else {
            reading = nil
            debugLog("[ChargerPowerProbe] 无充电器功率（电池供电或读取失败）")
            return
        }
        let sample = ChargerPowerReading(inputWatts: inputWatts, ratedWatts: reader.chargerWatts())
        reading = sample
        debugLog("[ChargerPowerProbe] \(ChargerPowerFormat.text(for: sample))")
    }
}
