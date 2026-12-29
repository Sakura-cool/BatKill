//  ChargerPowerMonitor.swift
//  BatKill
//
//  AC-side charger power observation (v0.3.0 AC-1001~AC-1013).
//
//  On AC the charger watch samples three readings every 5s (battery current,
//  live input power, negotiated/handshake power) into a 60s rolling window.
//  The verdict "the charger cannot keep up" is taken on a **smoothed** current
//  (median over the window, then EMA) with hysteresis and a dwell time, and
//  it only ever raises a **prompt** — it never suspends the apps by itself
//  (AC-1010, 用户口径 2026-12-29「停止动作先暂缓执行，由用户决定」).
//
//  Pure value type: samples in, verdict out. No timers, no IOKit, so every
//  rule is unit-testable (ChargerPowerMonitorTests).

import Foundation

/// One 5-second sample taken by the charger watch while on AC.
struct ChargerPowerSample: Equatable {
    /// When the sample was taken.
    let at: Date
    /// Battery current in milliamps (negative = the battery is discharging).
    let amperageMilliamps: Double?
    /// Live whole-system input power (`SystemPowerIn`), watts.
    let inputWatts: Double?
    /// Negotiated / total charger wattage, watts.
    let handshakeWatts: Double?
}

/// Which prompt copy fits the current readings (AC-1008).
enum ChargerPowerPromptKind: Equatable {
    /// Live input < 1W (or unreadable): the adapter is attached but not feeding.
    case notSupplying
    /// Live input >= 1W: the adapter feeds, but the load outruns it.
    case insufficient
}

/// Rolling window + median/EMA smoothing + hysteresis for the "charger cannot
/// keep up" prompt.
struct ChargerPowerMonitor {
    /// Observation window: the sensor refreshes roughly once a minute, so a
    /// 60s window always spans a full refresh.
    static let windowSeconds: TimeInterval = 60
    /// 5s cadence over the 60s window.
    static let maxSamples = 12
    /// EMA weight of the newest sample.
    static let emaAlpha: Double = 0.3
    /// Smoothed current below this (mA) counts as draining.
    static let enterThresholdMilliamps: Double = -100
    /// Smoothed current at or above this (mA) counts as recovered.
    static let exitThresholdMilliamps: Double = -20
    /// How long the drain must hold before a prompt may fire.
    static let enterDwellSeconds: TimeInterval = 15
    /// How long "recovered" must hold before the hysteresis clears.
    static let exitDwellSeconds: TimeInterval = 30
    /// No prompt may fire before this much time has passed on AC (AC-1001:
    /// the readings settle for tens of seconds after plug-in).
    static let settleSeconds: TimeInterval = 90
    /// Live input below this (W) is reported as "not supplying" (AC-1008).
    static let lowInputWatts: Double = 1

    /// Samples inside the current window, oldest first.
    private(set) var samples: [ChargerPowerSample] = []

    /// Drops the whole window (new AC episode).
    mutating func reset() {
        samples.removeAll()
    }

    /// Appends a sample and trims the window.
    mutating func record(_ sample: ChargerPowerSample) {
        samples.append(sample)
        prune(now: sample.at)
    }

    /// Trims samples older than the window and keeps at most `maxSamples`.
    mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.windowSeconds)
        samples.removeAll { $0.at < cutoff }
        if samples.count > Self.maxSamples {
            samples.removeFirst(samples.count - Self.maxSamples)
        }
    }

    /// Newest sample, if any.
    var latest: ChargerPowerSample? { samples.last }

    /// Per-sample smoothed current: median over the window ending at each
    /// sample, then an EMA across that series.
    func smoothedSeries() -> [(at: Date, milliamps: Double)] {
        var medians: [(at: Date, milliamps: Double)] = []
        for (index, sample) in samples.enumerated() {
            let cutoff = sample.at.addingTimeInterval(-Self.windowSeconds)
            let values = samples[0...index]
                .filter { $0.at >= cutoff }
                .compactMap(\.amperageMilliamps)
            guard let median = Self.median(values) else { continue }
            medians.append((sample.at, median))
        }
        guard let first = medians.first else { return [] }
        var ema = first.milliamps
        var series: [(at: Date, milliamps: Double)] = [(first.at, ema)]
        for item in medians.dropFirst() {
            ema = Self.emaAlpha * item.milliamps + (1 - Self.emaAlpha) * ema
            series.append((item.at, ema))
        }
        return series
    }

    /// Smoothed current at the newest sample, nil when no current was read.
    func smoothedAmperage() -> Double? {
        smoothedSeries().last?.milliamps
    }

    /// True when the smoothed current has stayed below the enter threshold for
    /// at least `enterDwellSeconds` (AC-1009). Any sample breaking the run
    /// resets it — the trailing-run calculation starts over on its own.
    func isSustainedDrain(now: Date) -> Bool {
        Self.sustainedDuration(series: smoothedSeries(), now: now) { value in
            value < Self.enterThresholdMilliamps
        } >= Self.enterDwellSeconds
    }

    /// True when the smoothed current has stayed at or above the exit threshold
    /// for at least `exitDwellSeconds` (hysteresis, AC-1009).
    func isSustainedClear(now: Date) -> Bool {
        Self.sustainedDuration(series: smoothedSeries(), now: now) { value in
            value >= Self.exitThresholdMilliamps
        } >= Self.exitDwellSeconds
    }

    /// Trailing duration for which `predicate` held over the smoothed series.
    static func sustainedDuration(series: [(at: Date, milliamps: Double)],
                                  now: Date,
                                  predicate: (Double) -> Bool) -> TimeInterval {
        guard let last = series.last, predicate(last.milliamps) else { return 0 }
        var start = last.at
        for item in series.reversed() {
            guard predicate(item.milliamps) else { break }
            start = item.at
        }
        return max(0, now.timeIntervalSince(start))
    }

    /// Whether the prompt is due (AC-1002): the AC episode is at least
    /// `settleSeconds` old and the drain has held for `enterDwellSeconds`.
    static func promptDue(episodeAge: TimeInterval, sustainedDrain: Bool) -> Bool {
        episodeAge >= settleSeconds && sustainedDrain
    }

    /// Which prompt copy the readings justify (AC-1008): only the live input
    /// decides, the drain verdict itself is current-based.
    static func promptKind(inputWatts: Double?) -> ChargerPowerPromptKind {
        guard let watts = inputWatts, watts >= lowInputWatts else { return .notSupplying }
        return .insufficient
    }

    /// Median of `values`, nil for an empty input.
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[middle] }
        return (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Exponential moving average over `values`, nil for an empty input.
    static func ema(_ values: [Double], alpha: Double = ChargerPowerMonitor.emaAlpha) -> Double? {
        guard let first = values.first else { return nil }
        var value = first
        for item in values.dropFirst() {
            value = alpha * item + (1 - alpha) * value
        }
        return value
    }
}
