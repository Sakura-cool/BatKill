//  PowerLoadReader.swift
//  BatKill
//
//  Reads the Mac's real-time power profile via IOKit's AppleSmartBattery
//  registry entry: instantaneous whole-system power draw, the connected
//  charger's rated wattage, battery health (max capacity vs design), and
//  current charge level. Used by the sequential restore scheduler to pace
//  restore launches by the power-curve SLOPE (dW/dt) so a low-power charger
//  cannot be overwhelmed into a battery-protection shutdown (v0.2.6 AC-620).
//
//  All values are read on demand from the registry (no polling timer), the
//  same event-driven style as BatteryMonitor — the reader is instantiated per
//  restore sequence and sampled once per launch step, adding zero idle cost.
//
//  Zero external dependencies (IOKit), mirroring SystemLoadReader.

import Foundation
import IOKit

/// The subset of `PowerLoadReader` consumed by the status-bar charger power
/// probe (v0.2.7 CHANGE-085). Extracted as a protocol so the probe can be
/// unit-tested with a stub reader instead of real IOKit hardware.
protocol PowerProfileReading {
    /// Instantaneous whole-system power draw in watts.
    func currentPowerWatts() -> Double?
    /// The connected charger's rated wattage (nil on battery power).
    func chargerWatts() -> Double?
    /// Whether an external power source (charger) is connected.
    func isExternalConnected() -> Bool
    /// Battery current in milliamps, signed: negative means the Mac is drawing
    /// from the battery, so the adapter is not covering the load (AC-808).
    func batteryAmperageMilliamps() -> Double?
    /// Total power of all attached chargers, in watts (v0.2.8 CHANGE-105): the
    /// popover's weak-charger hint judges this, so two adapters add up.
    func totalInputWatts() -> Double?
}

extension PowerProfileReading {
    /// No charger total by default: unit-test stubs only model the basic
    /// profile, and a missing total simply means "no hint".
    func totalInputWatts() -> Double? { nil }
}

/// Reads the power profile needed for slope-aware restore pacing.
/// All getters return nil when the AppleSmartBattery service or a property
/// is unavailable, so callers can degrade gracefully to CPU-only pacing.
final class PowerLoadReader: PowerProfileReading {
    /// Cached AppleSmartBattery IOKit service. Released on deinit.
    private var service: io_service_t = 0

    init() {
        service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    }

    deinit {
        if service != 0 {
            IOObjectRelease(service)
        }
    }

    private var isOpen: Bool { service != 0 }

    /// Reads a numeric property from a sub-dictionary of the battery entry.
    private func number(_ key: String, in dict: [String: Any]?) -> Double? {
        guard let dict, let num = dict[key] as? NSNumber else { return nil }
        return num.doubleValue
    }

    private func dict(_ key: String) -> [String: Any]? {
        guard isOpen,
              let cf = IORegistryEntryCreateCFProperty(
                  service, key as CFString, kCFAllocatorDefault, 0)?
                  .takeRetainedValue() else { return nil }
        return cf as? [String: Any]
    }

    /// Instantaneous whole-system power draw in watts.
    func currentPowerWatts() -> Double? {
        guard let telemetry = dict("PowerTelemetryData") else { return nil }
        // `SystemPowerIn` is in milliwatts.
        guard let mW = number("SystemPowerIn", in: telemetry) else { return nil }
        return mW / 1000
    }

    /// Rated wattage of the adapter that should be shown to the user: with
    /// several chargers plugged in it is the one contributing the most power
    /// (Apple's own election), never the weakest (v0.2.8 CHANGE-102).
    /// nil on battery power.
    func chargerWatts() -> Double? {
        let best = ChargerAdapterSelector.bestWatts(
            entries: adapterEntries(), bestIndex: int("BestAdapterIndex"))
        guard let best else {
            return number("Watts", in: dict("AdapterDetails"))
        }
        return best
    }

    /// Total power all attached chargers negotiated, in watts (v0.2.8
    /// CHANGE-102). This is what the restore gate judges, so two adapters add
    /// up instead of only the strongest one counting.
    func totalInputWatts() -> Double? {
        let ipd = dict("PowerDistribution").flatMap { number("IPDInputPower", in: $0) }
        return ChargerAdapterSelector.totalWatts(
            ipdInputMilliwatts: ipd, bestAdapterWatts: chargerWatts())
    }

    /// How many chargers the system reports (ChargerCount), for the gate log.
    func chargerCount() -> Int? {
        int("ChargerCount")
    }

    /// One entry per adapter in AppleRawAdapterDetails; detached adapters
    /// linger there with UsbHvcHvcIndex = 255 and no Description.
    private func adapterEntries() -> [ChargerAdapterSelector.Entry] {
        guard isOpen,
              let cf = IORegistryEntryCreateCFProperty(
                  service, "AppleRawAdapterDetails" as CFString,
                  kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let list = cf as? [[String: Any]] else { return [] }
        return list.enumerated().map { offset, entry in
            let hvcIndex = (entry["UsbHvcHvcIndex"] as? NSNumber)?.intValue
            let attached = hvcIndex != 255 && entry["Description"] != nil
            return ChargerAdapterSelector.Entry(
                index: offset,
                watts: (entry["Watts"] as? NSNumber)?.doubleValue,
                isAttached: attached)
        }
    }

    /// Reads a top-level integer property (e.g. BestAdapterIndex).
    private func int(_ key: String) -> Int? {
        guard isOpen,
              let cf = IORegistryEntryCreateCFProperty(
                  service, key as CFString, kCFAllocatorDefault, 0)?
                  .takeRetainedValue() else { return nil }
        return (cf as? NSNumber)?.intValue
    }

    /// Whether an external power source is connected. Used by the status-bar
    /// charger power probe as a hardware-level guard (the UI additionally
    /// checks `BatteryMonitor.isOnBattery`), so nothing is sampled on battery.
    func isExternalConnected() -> Bool {
        guard isOpen,
              let cf = IORegistryEntryCreateCFProperty(
                  service, "ExternalConnected" as CFString,
                  kCFAllocatorDefault, 0)?
                  .takeRetainedValue() else { return false }
        return (cf as? NSNumber)?.boolValue ?? false
    }

    /// Battery current in milliamps. Negative = discharging, i.e. the Mac is
    /// running off the battery even though an adapter is attached (AC-808: the
    /// plug is connected but nothing is being delivered). IOKit hands negative
    /// values back as unsigned 64-bit numbers, so the bit pattern is
    /// re-interpreted as signed here.
    func batteryAmperageMilliamps() -> Double? {
        guard isOpen,
              let cf = IORegistryEntryCreateCFProperty(
                  service, "InstantAmperage" as CFString,
                  kCFAllocatorDefault, 0)?
                  .takeRetainedValue(),
              let num = cf as? NSNumber else { return nil }
        return Double(Int64(bitPattern: num.uint64Value))
    }

    /// Battery health 0-1: FullChargeCapacity / DesignCapacity.
    func batteryHealth() -> Double? {
        guard let battery = dict("BatteryData") else { return nil }
        guard let full = number("AppleRawMaxCapacity", in: battery),
              let design = number("DesignCapacity", in: battery),
              design > 0 else { return nil }
        return full / design
    }

    /// Battery charge level 0-1 (CurrentCapacity is already a percentage 0-100).
    func batteryLevel() -> Double? {
        guard let battery = dict("BatteryData") else { return nil }
        guard let current = number("AppleRawCurrentCapacity", in: battery),
              let max = number("AppleRawMaxCapacity", in: battery),
              max > 0 else { return nil }
        return current / max
    }
}
