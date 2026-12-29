//  RecommendedCharger.swift
//  BatKill
//
//  Per-model "minimum recommended charger wattage" for the status-bar popover
//  (v0.2.8 CHANGE-091, AC-805). Answers one question: what is the lowest
//  charger wattage that keeps this Mac running while the battery is NOT
//  discharging?
//
//  Data provenance (checked 2026-12-26, full table in
//  versions/v0.2.8/engineering/tech-solution.md §5):
//    - 2026 models (M5 Pro/Max, M6): Apple's explicit per-model figure
//      "Minimum wattage recommended to charge the device" on the tech-specs
//      page (70W / 94W / 60W).
//    - M1-M5 models (2020-2025): Apple publishes no per-model minimum, so the
//      value is the lowest adapter Apple lists for that product line in
//      https://support.apple.com/en-us/109509 (14" Pro 67W, 16" Pro 140W,
//      13" Air 30W, 15" Air 35W, 13" Pro 61W).
//    - Intel models (v0.3.0 AC-1004, checked 2026-12-29): the adapter Apple
//      lists in the model's tech-specs page ("Battery and Power" / "In the
//      Box") — 30W Air, 61W 13" Pro, 87W 15" Pro, 96W 16" Pro, 29W 12" MacBook.
//      Only 2018-and-later models can run macOS 14; the 2016-2017 rows are
//      kept for completeness.
//
//  Unknown models return nil instead of guessing from a "MacBookPro" prefix:
//  the 14" and 16" chassis differ by 2x, and a wrong recommendation would
//  mislead a purchase.

import Foundation

/// Minimum recommended charger wattage lookup by Mac model identifier.
enum RecommendedCharger {

    /// Model identifier (`sysctl hw.model`) → lowest recommended charger
    /// wattage. One chassis with several chip configurations shares a value
    /// because Apple groups them under one product line.
    static let table: [String: Double] = [
        // ── MacBook Air ──
        "MacBookAir8,1": 30,    // 13" 2018 Intel
        "MacBookAir8,2": 30,    // 13" 2019 Intel
        "MacBookAir9,1": 30,    // 13" 2020 Intel
        "MacBookAir10,1": 30,   // 13" 2020 M1
        "Mac14,2": 30,          // 13.6" 2022 M2
        "Mac14,15": 35,         // 15.3" 2023 M2
        "Mac15,12": 30,         // 13.6" 2024 M3
        "Mac15,13": 35,         // 15.3" 2024 M3
        "Mac16,12": 30,         // 13.6" 2025 M4
        "Mac16,13": 35,         // 15.3" 2025 M4
        "Mac17,3": 30,          // 13.6" 2026 M5
        "Mac17,4": 35,          // 15.3" 2026 M5
        // ── MacBook Pro 13" ──
        "MacBookPro13,1": 61,   // 2016 Intel (2 TB3)
        "MacBookPro13,2": 61,   // 2016 Intel (4 TB3)
        "MacBookPro14,1": 61,   // 2017 Intel (2 TB3)
        "MacBookPro14,2": 61,   // 2017 Intel (4 TB3)
        "MacBookPro15,2": 61,   // 2018/2019 Intel (4 TB3)
        "MacBookPro15,4": 61,   // 2019 Intel (2 TB3)
        "MacBookPro16,2": 61,   // 2020 Intel (4 TB3)
        "MacBookPro16,3": 61,   // 2020 Intel (2 TB3)
        "MacBookPro17,1": 61,   // 2020 M1
        "Mac14,7": 61,          // 2022 M2
        // ── MacBook Pro 14" ──
        "MacBookPro18,3": 67,   // 2021 M1 Pro
        "MacBookPro18,4": 67,   // 2021 M1 Max
        "Mac14,5": 67,          // 2023 M2 Pro
        "Mac14,9": 67,          // 2023 M2 Max
        "Mac15,3": 67,          // 2023-11 M3
        "Mac15,6": 67,          // 2023-11 M3 Pro 11-core
        "Mac15,8": 67,          // 2023-11 M3 Pro 12-core
        "Mac15,10": 67,         // 2023-11 M3 Max
        "Mac16,1": 67,          // 2024 M4
        "Mac16,6": 67,          // 2024 M4 Pro
        "Mac16,8": 67,          // 2024 M4 Max
        "Mac17,2": 67,          // 2025 M5
        "Mac17,7": 70,          // 2026 M5 Pro (Apple 明文最小值)
        "Mac17,9": 70,          // 2026 M5 Max (Apple 明文最小值)
        "Mac17,11": 70,         // 2026 M5 Pro PROLED XDR (Apple 明文最小值)
        "Mac17,13": 70,         // 2026 M5 Max PROLED XDR (Apple 明文最小值)
        "Mac18,1": 60,          // 2026 M6 (Apple 明文最小值)
        // ── MacBook Pro 15" (Intel) ──
        "MacBookPro13,3": 87,   // 2016 Intel
        "MacBookPro14,3": 87,   // 2017 Intel
        "MacBookPro15,1": 87,   // 2018/2019 Intel
        "MacBookPro15,3": 87,   // 2018/2019 Intel (BTO)
        // ── MacBook Pro 16" ──
        "MacBookPro16,1": 96,   // 2019 Intel
        "MacBookPro16,4": 96,   // 2019 Intel (5600M)
        "MacBookPro18,1": 140,  // 2021 M1 Pro
        "MacBookPro18,2": 140,  // 2021 M1 Max
        "Mac14,6": 140,         // 2023 M2 Pro
        "Mac14,10": 140,        // 2023 M2 Max
        "Mac15,7": 140,         // 2023-11 M3 Pro
        "Mac15,9": 140,         // 2023-11 M3 Max
        "Mac15,11": 140,        // 2023-11 M3 Max
        "Mac16,7": 140,         // 2024 M4 Pro
        "Mac16,5": 140,         // 2024 M4 Max
        "Mac17,6": 94,          // 2026 M5 Pro (Apple 明文最小值)
        "Mac17,8": 94,          // 2026 M5 Max (Apple 明文最小值)
        "Mac17,10": 94,         // 2026 M5 Pro PROLED XDR (Apple 明文最小值)
        "Mac17,12": 94,         // 2026 M5 Max PROLED XDR (Apple 明文最小值)
        // ── MacBook 12" (Intel) ──
        "MacBook9,1": 29,       // 2016 Intel
        "MacBook10,1": 29       // 2017 Intel
    ]

    /// Lowest recommended wattage for a model identifier, nil when the model
    /// is not in the table (the UI then renders nothing rather than a guess).
    static func minimumWatts(forModel model: String) -> Double? {
        table[model.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// "≥67W" label for a model identifier, nil when the model is unknown.
    static func label(forModel model: String) -> String? {
        guard let watts = minimumWatts(forModel: model) else { return nil }
        return "≥" + ChargerPowerFormat.rated(watts)
    }

    /// This Mac's model identifier (`sysctl hw.model`), read once.
    static let currentModel: String? = readCurrentModel()

    /// Label for this Mac, nil when its model is not in the table.
    static var currentLabel: String? {
        currentModel.flatMap(label(forModel:))
    }

    /// This Mac's minimum recommended wattage (AC-807 charger gate), nil when
    /// the model is not in the table.
    static var currentMinimumWatts: Double? {
        currentModel.flatMap(minimumWatts(forModel:))
    }

    /// Reads `hw.model` (e.g. "MacBookPro18,3"); nil if sysctl fails.
    private static func readCurrentModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
