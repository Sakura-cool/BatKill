//  RecommendedChargerTests.swift
//  BatKill Tests
//
//  Tests for the per-model recommended charger wattage lookup (v0.2.8
//  CHANGE-091, AC-805), the gated-restore explanation copy (CHANGE-092,
//  AC-806) and the charger-insufficient gate (CHANGE-093, AC-807). All are
//  pure functions so no IOKit / localization manager is involved.

import Foundation

final class RecommendedChargerTests: TestCase {
    let name = "RecommendedChargerTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testModelTable()
        testLabel()
        testChargerGate()
        testGateCopy()
    }

    // MARK: - RecommendedCharger (AC-805)

    func testModelTable() {
        runTest("推荐功率：本机 MacBookPro18,3（14\" M1 Pro）→ 67W") {
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "MacBookPro18,3"), 67)
        }

        runTest("推荐功率：14\" 与 16\" 分档不混用") {
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac14,5"), 67, "14\" M2 Pro")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac14,6"), 140, "16\" M2 Pro")
        }

        runTest("推荐功率：Air 分档 13\" 30W / 15\" 35W") {
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac14,2"), 30)
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac14,15"), 35)
        }

        runTest("推荐功率：2026 机型用 Apple 明文最小值（70W / 94W / 60W）") {
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac17,7"), 70, "14\" M5 Pro")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac17,6"), 94, "16\" M5 Pro")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "Mac18,1"), 60, "14\" M6")
        }

        runTest("推荐功率：未收录机型 → nil（不按前缀猜值）") {
            XCTAssertNil(RecommendedCharger.minimumWatts(forModel: "Mac99,9"))
            XCTAssertNil(RecommendedCharger.minimumWatts(forModel: "iMac20,1"),
                         "桌面机型不在笔记本口径内")
            XCTAssertNil(RecommendedCharger.minimumWatts(forModel: ""))
        }

        runTest("推荐功率：机型标识符前后空白可匹配") {
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "  MacBookPro18,3\n"), 67)
        }

        runTest("推荐功率：机型表全部为正数且键非空") {
            XCTAssertTrue(RecommendedCharger.table.count > 20, "机型表应覆盖 Air / Pro 全系列")
            for (model, watts) in RecommendedCharger.table {
                XCTAssertFalse(model.isEmpty, "机型标识符不得为空")
                XCTAssertTrue(watts > 0, "\(model) 推荐功率必须为正数")
            }
        }
    }

    // MARK: - Label formatting

    func testLabel() {
        runTest("推荐功率标签：整数瓦数不带小数（≥67W / ≥140W）") {
            XCTAssertEqual(RecommendedCharger.label(forModel: "MacBookPro18,3"), "≥67W")
            XCTAssertEqual(RecommendedCharger.label(forModel: "MacBookPro18,1"), "≥140W")
            XCTAssertEqual(RecommendedCharger.label(forModel: "MacBookAir10,1"), "≥30W")
        }

        runTest("推荐功率标签：未收录机型 → nil（UI 不渲染该行）") {
            XCTAssertNil(RecommendedCharger.label(forModel: "Mac99,1"))
        }
    }

    // MARK: - Charger-insufficient gate (AC-807)

    func testChargerGate() {
        runTest("功率门控：65W 接 67W 推荐 → 不算不足（推荐值是快充口径，不是运行下限）") {
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 65, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 100, recommendedWatts: 67))
        }

        runTest("功率门控：96W 接 140W → 不到一半才算不足") {
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 30, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 96, recommendedWatts: 140),
                           "96W 已达 140W 推荐的 69%，不再判不足")
        }

        runTest("功率门控：阈值 = 推荐×50%（33W 不足 / 34W 充足；69W 不足 / 70W 充足）") {
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 33, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 34, recommendedWatts: 67))
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 69, recommendedWatts: 140))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 70, recommendedWatts: 140))
            // 0 值 / 负值不得误判为「功率不足」（读不到归等待态处理）。
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 0, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: -1, recommendedWatts: 67))
        }

        runTest("Intel 机型推荐功率表（v0.3.0 AC-1004）：抽查 4 个机型") {
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "MacBookPro16,1"), 96,
                           "16\" 2019 Intel → 96W")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "MacBookAir8,1"), 30,
                           "Air 2018 Intel → 30W")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "MacBookPro15,2"), 61,
                           "13\" 2018/2019 Intel → 61W")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "MacBookPro15,1"), 87,
                           "15\" 2018/2019 Intel → 87W")
            XCTAssertEqual(RecommendedCharger.minimumWatts(forModel: "MacBook10,1"), 29,
                           "12\" 2017 Intel → 29W")
            XCTAssertEqual(RecommendedCharger.table.count, 60, "表内 60 个机型标识符（含 Intel 19 个）")
        }

        runTest("功率门控：读不到额定 / 机型未收录 / 非法值 → 不判定（不误拦）") {
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: nil, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 30, recommendedWatts: nil))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 0, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: -5, recommendedWatts: 67))
        }
    }

    // MARK: - Gated restore copy (AC-806)

    func testGateCopy() {
        let zhCopy: (String, String) -> String = { _, zhText in zhText }

        runTest("门控文案：电量不足 → 说明原因并暂停恢复") {
            let text = gatePausedExplanation(reason: .lowBattery, count: 3, translate: zhCopy)
            XCTAssertEqual(text, "因电量低于 20%，3 个应用暂停恢复")
            XCTAssertTrue(englishGateCopy(.lowBattery, count: 3).contains("paused"),
                          "英文同样要表达「暂停恢复」")
        }

        runTest("门控文案：用户暂停 / 电源接触不良 各用对应原因") {
            XCTAssertEqual(gatePausedExplanation(reason: .paused, count: 1, translate: zhCopy),
                           "因自动恢复已暂停，1 个应用暂停恢复")
            XCTAssertEqual(gatePausedExplanation(reason: .contactIssue, count: 2, translate: zhCopy),
                           "因电源接触不良，2 个应用暂停恢复")
            XCTAssertEqual(gatePausedExplanation(reason: .insufficientCharger, count: 2, translate: zhCopy),
                           "充电器功率不足，2 个应用恢复暂缓")
        }

        runTest("门控文案：计数为 0 时文案仍稳定（无崩溃 / 无空串）") {
            let text = gatePausedExplanation(reason: .lowBattery, count: 0, translate: zhCopy)
            XCTAssertEqual(text, "因电量低于 20%，0 个应用暂停恢复")
        }
    }

    /// Production English branch for the same reason/count pair.
    private func englishGateCopy(_ reason: RestoreGateReason, count: Int) -> String {
        gatePausedExplanation(reason: reason, count: count, translate: { enText, _ in enText })
    }
}
