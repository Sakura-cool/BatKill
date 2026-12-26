//  ChargerAdapterSelectorTests.swift
//  BatKill Tests
//
//  Tests for v0.2.8 CHANGE-102: with several chargers plugged in, the real-time
//  input is the sum, the displayed rated wattage is the adapter contributing the
//  most power (never the weakest), and the restore gate judges the sum.

import Foundation

final class ChargerAdapterSelectorTests: TestCase {
    let name = "ChargerAdapterSelectorTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testElectedAdapterWins()
        testElectionFallsBackToHighestAttached()
        testDetachedLeftoverNeverWins()
        testTotalSumsEveryCharger()
        testMultiChargerDetection()
        testGateJudgesTheTotal()
    }

    private func entry(_ index: Int, _ watts: Double?, attached: Bool = true) -> ChargerAdapterSelector.Entry {
        ChargerAdapterSelector.Entry(index: index, watts: watts, isAttached: attached)
    }

    private func testElectedAdapterWins() {
        runTest("bestWatts：系统选举的适配器优先（哪怕额定更低，它就是实际出力的那个）") {
            // 65W 已拔（残留项），30W 与 65W 都插着，系统选举 30W 为主供。
            let entries = [entry(0, 65, attached: false), entry(1, 30), entry(2, 65)]
            XCTAssertEqual(ChargerAdapterSelector.bestWatts(entries: entries, bestIndex: 1), 30,
                           "按系统选举展示，而不是取最高额定")
            XCTAssertEqual(ChargerAdapterSelector.bestWatts(entries: entries, bestIndex: 2), 65,
                           "选举指向另一项时跟着切")
        }
    }

    private func testElectionFallsBackToHighestAttached() {
        runTest("bestWatts：选举缺失/越界时取已插入项里的最高额定，不取最低") {
            let entries = [entry(0, 30), entry(1, 96)]
            XCTAssertEqual(ChargerAdapterSelector.bestWatts(entries: entries, bestIndex: nil), 96)
            XCTAssertEqual(ChargerAdapterSelector.bestWatts(entries: entries, bestIndex: 7), 96,
                           "越界下标退化为最高额定")
            XCTAssertEqual(ChargerAdapterSelector.bestWatts(entries: entries, bestIndex: -1), 96)
        }
    }

    private func testDetachedLeftoverNeverWins() {
        runTest("bestWatts：拔掉的残留项（UsbHvcHvcIndex=255）不会被选中") {
            let entries = [entry(0, 140, attached: false), entry(1, 30)]
            XCTAssertEqual(ChargerAdapterSelector.bestWatts(entries: entries, bestIndex: 0), 30,
                           "选举指向残留项时退回已插入项")
            XCTAssertNil(ChargerAdapterSelector.bestWatts(entries: [], bestIndex: 0),
                         "没有适配器项时返回 nil")
            XCTAssertNil(ChargerAdapterSelector.bestWatts(entries: [entry(0, nil)], bestIndex: nil),
                         "读不到额定也不编造")
        }
    }

    private func testTotalSumsEveryCharger() {
        runTest("totalWatts：IPD 汇总功率优先（多充电器相加），缺失时退回单个适配器") {
            XCTAssertEqual(ChargerAdapterSelector.totalWatts(ipdInputMilliwatts: 95_000,
                                                             bestAdapterWatts: 65), 95,
                           "65W + 30W → 判定用 95W")
            XCTAssertEqual(ChargerAdapterSelector.totalWatts(ipdInputMilliwatts: nil,
                                                             bestAdapterWatts: 65), 65,
                           "读不到汇总时保持单适配器口径（CHANGE-096）")
            XCTAssertEqual(ChargerAdapterSelector.totalWatts(ipdInputMilliwatts: 0,
                                                             bestAdapterWatts: 65), 65,
                           "0 视为未读到，不把功率判成 0W")
            XCTAssertNil(ChargerAdapterSelector.totalWatts(ipdInputMilliwatts: nil, bestAdapterWatts: nil))
        }
    }

    private func testMultiChargerDetection() {
        runTest("isMultiCharger：只有系统报了 2 个以上才算多充电器") {
            XCTAssertFalse(ChargerAdapterSelector.isMultiCharger(count: nil), "读不到按单个处理")
            XCTAssertFalse(ChargerAdapterSelector.isMultiCharger(count: 1))
            XCTAssertTrue(ChargerAdapterSelector.isMultiCharger(count: 2))
            XCTAssertTrue(ChargerAdapterSelector.isMultiCharger(count: 3))
        }
    }

    private func testGateJudgesTheTotal() {
        runTest("多充电器：门控按总和判定，弱充电器不单独拖住恢复") {
            let total = ChargerAdapterSelector.totalWatts(ipdInputMilliwatts: 95_000, bestAdapterWatts: 65)
            XCTAssertNil(chargerHoldReason(inputWatts: total, amperageMilliamps: 900),
                         "总和 ≥5W + 已读到电流 + 未放电 → 放行")
            XCTAssertEqual(chargerHoldReason(inputWatts: total, amperageMilliamps: nil),
                           .chargerPowerPending, "总和够但电流未知 → 等待观察")
            XCTAssertEqual(chargerHoldReason(inputWatts: total, amperageMilliamps: -1600),
                           .chargerNotSupplying, "放电 → 未在供电（无论总和多大）")

            let weakTotal = ChargerAdapterSelector.totalWatts(ipdInputMilliwatts: 3_000, bestAdapterWatts: 3)
            XCTAssertEqual(chargerHoldReason(inputWatts: weakTotal, amperageMilliamps: 900),
                           .chargerPowerPending, "总和 <5W → 正在读取")
        }
    }
}
