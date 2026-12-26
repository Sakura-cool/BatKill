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
    }

    private func dispatch(insufficient: Bool, battery: Double, onAC: Bool = true,
                          suspended: Bool = false) -> ChargerPowerDispatch {
        chargerPowerDispatch(insufficient: insufficient, batteryPercent: battery,
                             onAC: onAC, suspended: suspended)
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

    private func testThresholdIsHalfTheRecommendation() {
        runTest("阈值常量：电量门槛 20%，功率门槛仍是推荐×50%") {
            XCTAssertEqual(chargerInsufficiencyBatteryThreshold, 20)
        }
    }
}
