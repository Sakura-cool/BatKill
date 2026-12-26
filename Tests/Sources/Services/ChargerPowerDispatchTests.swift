//  ChargerPowerDispatchTests.swift
//  BatKill Tests
//
//  Tests for v0.2.8 CHANGE-103 (用户口径 2026-12-27): 文案按「总功率 < 推荐×50%」
//  判定、不看电量；动作在这之上再加电量条件 —— 电量 ≥20% 什么都不做，<20% 才挂起
//  选中程序。换上够用的充电器（总功率达标）后恢复。

import Foundation

final class ChargerPowerDispatchTests: TestCase {
    let name = "ChargerPowerDispatchTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testWeakChargerBelow20Suspends()
        testWeakChargerAtOrAbove20DoesNothing()
        testStrongChargerRestoresSuspendedApps()
        testStrongChargerWithNothingSuspendedDoesNothing()
        testBatteryStateIsLeftToThePowerQueue()
        testThresholdIsHalfTheRecommendation()
        testWeakChargerHintIgnoresBatteryLevel()
        testDrainingOnACDSuspendsRegardlessOfBattery()
        testSupplyReturnedButChargerStillWeakStaysSuspended()
    }

    private func dispatch(insufficient: Bool, battery: Double, onAC: Bool = true,
                          suspended: Bool = false,
                          notSupplying: Bool = false) -> ChargerPowerDispatch {
        chargerPowerDispatch(insufficient: insufficient, batteryPercent: battery,
                             onAC: onAC, suspended: suspended,
                             notSupplying: notSupplying)
    }

    private func testWeakChargerBelow20Suspends() {
        runTest("功率不足 + 电量 <20% → 挂起选中程序（动作判定加电量）") {
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 12), .suspend)
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 19.9), .suspend)
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 5, suspended: true), .none,
                           "同一轮挂起只做一次，不重复终止")
        }
    }

    private func testWeakChargerAtOrAbove20DoesNothing() {
        runTest("功率不足但电量 ≥20% → 什么都不做（文案照旧显示「恢复暂缓」）") {
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 20), .none)
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 80), .none)
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 100, suspended: true), .none,
                           "电量回到 20% 以上也不再挂起")
        }
    }

    private func testStrongChargerRestoresSuspendedApps() {
        runTest("功率达标且之前挂起过 → 恢复（换上大功率充电器/移除弱充电器）") {
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 8, suspended: true), .restore)
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 95, suspended: true), .restore)
        }
    }

    private func testStrongChargerWithNothingSuspendedDoesNothing() {
        runTest("功率达标且没有挂起过 → 不进行任何操作（不重复恢复）") {
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 30, suspended: false), .none)
        }
    }

    private func testBatteryStateIsLeftToThePowerQueue() {
        runTest("电池供电 → 交给电源队列，充电器判定不介入") {
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 10, onAC: false), .none)
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 10, onAC: false,
                                         suspended: true), .none)
        }
    }

    private func testWeakChargerHintIgnoresBatteryLevel() {
        runTest("功率不足提示不看电量：AC + 总功率 < 推荐×50% + 有待恢复项即显示（CHANGE-105）") {
            XCTAssertTrue(chargerInsufficiencyHintVisible(totalWatts: 30, recommendedWatts: 67,
                                                          onAC: true, gated: false, pendingCount: 2),
                          "30W 接 67W 需求：电量多少都该提示功率较小")
            XCTAssertFalse(chargerInsufficiencyHintVisible(totalWatts: 65, recommendedWatts: 67,
                                                           onAC: true, gated: false, pendingCount: 2),
                           "65W 接 67W 需求不算不足（容差）")
            XCTAssertFalse(chargerInsufficiencyHintVisible(totalWatts: 30, recommendedWatts: 67,
                                                           onAC: true, gated: true, pendingCount: 2),
                           "门控已成立时由门控文案说明原因，不重复提示")
            XCTAssertFalse(chargerInsufficiencyHintVisible(totalWatts: 30, recommendedWatts: 67,
                                                           onAC: true, gated: false, pendingCount: 0),
                           "没有待恢复项时不显示")
            XCTAssertFalse(chargerInsufficiencyHintVisible(totalWatts: 30, recommendedWatts: 67,
                                                           onAC: false, gated: false, pendingCount: 2),
                           "电池态不显示")
            XCTAssertFalse(chargerInsufficiencyHintVisible(totalWatts: nil, recommendedWatts: 67,
                                                           onAC: true, gated: false, pendingCount: 2),
                           "读不到总功率不提示（不误报）")
            XCTAssertFalse(chargerInsufficiencyHintVisible(totalWatts: 30, recommendedWatts: nil,
                                                           onAC: true, gated: false, pendingCount: 2),
                           "机型未收录不提示（不猜值）")
        }
    }

    private func testDrainingOnACDSuspendsRegardlessOfBattery() {
        runTest("接电却在放电 → 挂起选中程序（CHANGE-104，与电量无关）") {
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 80, notSupplying: true),
                           .suspend, "65W 插着但机器在用电池：功率够也要挂起")
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 90, notSupplying: true),
                           .suspend, "「未在供电」优先于功率不足判定")
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 80, suspended: true,
                                         notSupplying: true), .none, "同一轮不重复终止")
        }
    }

    private func testSupplyReturnedButChargerStillWeakStaysSuspended() {
        runTest("供电恢复但功率不足 + 电量 <20% → 保持挂起（不恢复）") {
            XCTAssertEqual(self.dispatch(insufficient: true, battery: 12, suspended: true), .none,
                           "用户口径：除非同时功率不足 + 电量 <20%，否则供电恢复后恢复运行")
            XCTAssertEqual(self.dispatch(insufficient: false, battery: 12, suspended: true), .restore,
                           "功率达标后即使电量仍低也恢复（与 AC-617 的低电量门控各自独立）")
        }
    }

    private func testThresholdIsHalfTheRecommendation() {
        runTest("阈值常量：电量门槛 20%，功率门槛仍是推荐×50%") {
            XCTAssertEqual(chargerInsufficiencyBatteryThreshold, 20)
        }
    }
}
