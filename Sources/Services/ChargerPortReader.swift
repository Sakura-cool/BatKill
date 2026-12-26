//  ChargerPortReader.swift
//  BatKill
//
//  Reads WHICH physical port is delivering power (v0.2.8 CHANGE-099).
//  真机 2026-12-27：用户会换不同充电器 / 插不同口测试，而门控日志里只有
//  功率数字，无法区分「同一个坏口」和「坏充电器」，所以把供电口一并留档。
//
//  Data source (IOKit, zero external dependencies):
//    - `AppleSmartBattery/PortControllerInfo`: one entry per port, in the
//      machine's port order. Only the port actually delivering power has a
//      non-zero `PortControllerMaxPower` (negotiated power, milliwatts).
//    - Port names come from the `PortDescription` property of the
//      `AppleTCControllerType10` (USB-C@1…n) and `AppleTCControllerType11`
//      (MagSafe 3) nodes — 真机 MacBookPro18,3 上为 USB-C@1/@2/@3 + MagSafe 3@1，
//      与 `PortControllerInfo` 的四项一一对应（供电项 attach=8 ↔ USB-C@3
//      ConnectionCount=8；MagSafe attach=0 ↔ ConnectionCount=0）。
//
//  The port identity deliberately does NOT take part in the restore gate: these
//  fields describe PD negotiation, which is the same fact as the handshake
//  wattage (`AdapterDetails.Watts`); whether power is really delivered can only
//  be told by the battery current. So this reader only feeds the log.

import Foundation
import IOKit

/// Which port is delivering power, for the gate log.
struct ChargerPortReading: Equatable {
    /// 1-based index in `PortControllerInfo`.
    let index: Int
    /// Port name such as `USB-C@3` / `MagSafe 3@1`; nil when the layout could
    /// not be mapped (entry count ≠ port count).
    let name: String?
    /// Power the port negotiated, in watts.
    let maxPowerWatts: Double?

    /// `USB-C@3`, or `端口 #3` when the name is unknown. Test/API only —
    /// the log uses `logText`, which spells the fallback as `#3` to avoid the
    /// doubled 「供电端口 端口 #3」 (CHANGE-106 ④).
    var label: String {
        name ?? "端口 #\(index)"
    }

    /// One-line form for the gate log: `供电端口 USB-C@3（协商 65W）`.
    var logText: String {
        // label already reads 端口 #3 when the layout could not be mapped, so
        // prefixing it with 供电端口 would print 供电端口 端口 #3.
        let port = name ?? "#\(index)"
        guard let watts = maxPowerWatts else { return "供电端口 \(port)" }
        return "供电端口 \(port)（协商 \(String(format: "%.0fW", watts))）"
    }
}

/// Pure resolution so the mapping can be unit-tested without real hardware.
enum ChargerPortResolver {
    /// One `PortControllerInfo` entry.
    struct PortEntry: Equatable {
        let index: Int
        let maxPowerMilliwatts: Double?
        let attachCount: Int?
    }

    /// The port with the largest non-zero negotiated power, named when
    /// `names` lines up one-to-one with `entries`.
    static func resolve(names: [String], entries: [PortEntry]) -> ChargerPortReading? {
        let active = entries.max { ($0.maxPowerMilliwatts ?? 0) < ($1.maxPowerMilliwatts ?? 0) }
        guard let active,
              let milliwatts = active.maxPowerMilliwatts,
              milliwatts > 0,
              active.index >= 1, active.index <= entries.count else { return nil }
        let name = names.count == entries.count ? names[active.index - 1] : nil
        return ChargerPortReading(index: active.index, name: name, maxPowerWatts: milliwatts / 1000)
    }
}

/// Reads the delivering port on demand (no polling timer, no cached state).
struct ChargerPortReader {
    /// The delivering port, or nil when no port reports negotiated power.
    func activePort() -> ChargerPortReading? {
        ChargerPortResolver.resolve(names: portNames(), entries: entries())
    }

    /// Port names in `PortControllerInfo` order: USB-C first, then MagSafe.
    private func portNames() -> [String] {
        portDescriptions(matching: "AppleTCControllerType10")
            + portDescriptions(matching: "AppleTCControllerType11")
    }

    private func portDescriptions(matching className: String) -> [String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var names: [String] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            if let value = IORegistryEntryCreateCFProperty(
                    service, "PortDescription" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String {
                names.append(value.replacingOccurrences(of: "Port-", with: ""))
            }
            IOObjectRelease(service)
        }
        return names.sorted { portNumber(of: $0) < portNumber(of: $1) }
    }

    /// Trailing `@n` of a port name, for stable ordering.
    private func portNumber(of name: String) -> Int {
        guard let at = name.lastIndex(of: "@") else { return 0 }
        return Int(name[name.index(after: at)...]) ?? 0
    }

    private func entries() -> [ChargerPortResolver.PortEntry] {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [] }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(
                  service, "PortControllerInfo" as CFString, kCFAllocatorDefault, 0)?
                  .takeRetainedValue() as? [[String: Any]] else { return [] }
        return value.enumerated().map { offset, entry in
            ChargerPortResolver.PortEntry(
                index: offset + 1,
                maxPowerMilliwatts: (entry["PortControllerMaxPower"] as? NSNumber)?.doubleValue,
                attachCount: (entry["PortControllerAttachCount"] as? NSNumber)?.intValue)
        }
    }
}
