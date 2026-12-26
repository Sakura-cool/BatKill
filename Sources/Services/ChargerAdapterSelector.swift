//  ChargerAdapterSelector.swift
//  BatKill
//
//  Picks the charger's numbers when MORE THAN ONE adapter is plugged in
//  (v0.2.8 CHANGE-102, 用户口径 2026-12-27).
//
//  The rule the user set:
//    - 实时输入（显示）＝ 所有充电器之和；
//    - 额定 / 握手（显示）＝ 取「贡献实时功率最高」的那个适配器，
//      **不能取最低的**；
//    - 门控判定 ＝ 按总和判定。
//
//  What macOS actually exposes (真机 MacBookPro18,3 取证):
//    - `AppleSmartBattery/PowerTelemetryData/SystemPowerIn`：全系统实时输入
//      功率（mW），本来就是所有输入之和；
//    - `AppleSmartBattery/PowerDistribution/IPDInputPower`：IPD 汇总输入功率
//      （mW），单充电器实测等于该适配器握手功率（65W → 65000）；
//    - `AppleSmartBattery/AppleRawAdapterDetails`：每个适配器一条
//      （`Watts` / `UsbHvcHvcIndex`，拔掉的适配器会留下 `UsbHvcHvcIndex=255`
//      的残留项，没有 `Description`）；
//    - `AppleSmartBattery/BestAdapterIndex`：系统自己选举出的主导适配器在
//      上面数组里的下标 —— 这是「贡献最高的那个适配器」唯一可用的系统口径，
//      因为**逐适配器的实时功率没有暴露**，只有合计值。
//
//  So the per-adapter real-time split cannot be measured; the best available
//  proxy is Apple's own election (`BestAdapterIndex`), with the highest-watt
//  attached entry as the fallback. That satisfies 「按最高那个展示，不取最低」
//  and never lets a stale/detached entry win.

import Foundation

/// Pure selection rules for multi-charger setups, unit-testable without IOKit.
enum ChargerAdapterSelector {
    /// One entry of `AppleRawAdapterDetails`.
    struct Entry: Equatable {
        /// 0-based position in the array (`BestAdapterIndex` indexes into it).
        let index: Int
        /// The adapter's rated wattage, in watts.
        let watts: Double?
        /// Whether this entry is an attached adapter. Detached adapters stay in
        /// the array with `UsbHvcHvcIndex = 255` and no `Description`.
        let isAttached: Bool
    }

    /// Rated wattage of the adapter that should be shown in the popover.
    ///
    /// Apple's election wins when it points at an attached entry with a usable
    /// wattage; otherwise the highest-watt attached entry is used. Never the
    /// minimum, and never a detached leftover.
    static func bestWatts(entries: [Entry], bestIndex: Int?) -> Double? {
        if let bestIndex,
           bestIndex >= 0, bestIndex < entries.count,
           let elected = entries[bestIndex].watts, elected > 0,
           entries[bestIndex].isAttached {
            return elected
        }
        return entries
            .filter { $0.isAttached && ($0.watts ?? 0) > 0 }
            .compactMap { $0.watts }
            .max()
    }

    /// Total power every attached charger negotiated, in watts — what the
    /// restore gate judges (用户口径「相关判定也是根据总和进行判定」).
    ///
    /// `ipdInputMilliwatts` is the IPD's summed input power and wins when it is
    /// usable; the single-adapter handshake is the fallback, so a machine that
    /// reports no `PowerDistribution` keeps the CHANGE-096~100 behaviour.
    static func totalWatts(ipdInputMilliwatts: Double?, bestAdapterWatts: Double?) -> Double? {
        if let milliwatts = ipdInputMilliwatts, milliwatts > 0 {
            return milliwatts / 1000
        }
        return bestAdapterWatts
    }

    /// True when more than one adapter is attached, i.e. the total is a sum
    /// rather than one adapter's handshake. `ChargerCount` is the system's own
    /// count; nil/unreadable counts as one so the copy never claims a sum.
    static func isMultiCharger(count: Int?) -> Bool {
        (count ?? 1) > 1
    }
}
