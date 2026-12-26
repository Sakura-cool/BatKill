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
        runTest("功率门控：65W 接 67W 推荐 → 不算不足（容差吸收 67W 适配器上报 65W）") {
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 65, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 100, recommendedWatts: 67))
        }

        runTest("功率门控：30W 接 67W / 96W 接 140W → 判为不足") {
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 30, recommendedWatts: 67))
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 96, recommendedWatts: 140))
        }

        runTest("功率门控：容差边界 67×0.9=60.3W（60W 不足 / 61W 充足）") {
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 60, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 61, recommendedWatts: 67))
        }

        runTest("功率门控：实际输入 ≈0（插电后 telemetry 未就绪）判为未供电") {
            XCTAssertTrue(chargerIsNotDelivering(inputWatts: 0))
            XCTAssertTrue(chargerIsNotDelivering(inputWatts: 0.004), "0.004W 会显示成 0.00W")
            XCTAssertTrue(chargerIsNotDelivering(inputWatts: 0.05))
            XCTAssertFalse(chargerIsNotDelivering(inputWatts: 0.1))
            XCTAssertFalse(chargerIsNotDelivering(inputWatts: 13.755))
            XCTAssertFalse(chargerIsNotDelivering(inputWatts: nil), "读不到输入功率不拦（不误拦）")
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
                           "因充电器功率不足，2 个应用暂停恢复")
        }

        runTest("门控文案：不再出现「将在接电时恢复」的承诺句") {
            for reason in [RestoreGateReason.lowBattery, .paused, .contactIssue, .insufficientCharger] {
                let text = gatePausedExplanation(reason: reason, count: 5, translate: zhCopy)
                XCTAssertFalse(text.contains("将在接电时恢复"),
                               "受约束时不得承诺自动恢复")
                XCTAssertTrue(text.contains("暂停恢复"))
            }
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
