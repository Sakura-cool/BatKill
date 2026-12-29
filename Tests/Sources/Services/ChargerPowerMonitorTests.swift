//  ChargerPowerMonitorTests.swift
//  BatKill Tests
//
//  Tests for v0.3.0 AC-1002 / AC-1008 / AC-1009: multi-sample observation,
//  median + EMA smoothing, hysteresis with a dwell time, and the prompt
//  attribution (not supplying vs insufficient).

import Foundation

final class ChargerPowerMonitorTests: TestCase {
    let name = "ChargerPowerMonitorTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testMedian()
        testEMA()
        testWindowPruning()
        testSustainedDrain()
        testHysteresisClear()
        testPromptKind()
        testPromptDue()
        testSmoothedSeries()
    }

    // MARK: - Helpers

    private func sample(_ at: TimeInterval, mA: Double?, input: Double? = 10) -> ChargerPowerSample {
        ChargerPowerSample(at: Date(timeIntervalSince1970: at),
                           amperageMilliamps: mA,
                           inputWatts: input,
                           handshakeWatts: 65)
    }

    // MARK: - Pure helpers

    private func testMedian() {
        runTest("中位数：奇偶长度与空集") {
            XCTAssertEqual(ChargerPowerMonitor.median([3, 1, 2]), 2, "奇数取中间")
            XCTAssertEqual(ChargerPowerMonitor.median([1, 2, 3, 4]), 2.5, "偶数取中间两个的平均")
            XCTAssertNil(ChargerPowerMonitor.median([]), "空集 → nil")
            XCTAssertEqual(ChargerPowerMonitor.median([-1350]), -1350)
        }
    }

    private func testEMA() {
        runTest("EMA：α=0.3 单步与多步") {
            XCTAssertEqualWithAccuracy(ChargerPowerMonitor.ema([-1000]) ?? 0, -1000, accuracy: 0.001)
            let value = ChargerPowerMonitor.ema([-1000, -2000]) ?? 0
            XCTAssertEqualWithAccuracy(value, 0.3 * -2000 + 0.7 * -1000, accuracy: 0.001,
                                       "新值权重 0.3")
            XCTAssertNil(ChargerPowerMonitor.ema([]), "空集 → nil")
        }
    }

    private func testWindowPruning() {
        runTest("窗口裁剪：超过 60s 的样本被丢弃，最多保留 12 个") {
            var monitor = ChargerPowerMonitor()
            for index in 0..<20 {
                monitor.record(sample(TimeInterval(index * 5), mA: -100))
            }
            XCTAssertEqual(monitor.samples.count, 12, "最多 12 个样本")
            XCTAssertEqual(monitor.samples.first?.at, Date(timeIntervalSince1970: 40),
                           "最旧保留 t=40（60s 窗口内）")

            var single = ChargerPowerMonitor()
            single.record(sample(0, mA: -100))
            single.record(sample(120, mA: -100))
            XCTAssertEqual(single.samples.count, 1, "t=0 超出 60s 窗口被丢弃")
            XCTAssertEqual(single.samples.first?.at, Date(timeIntervalSince1970: 120))
        }
    }

    // MARK: - Verdicts

    private func testSustainedDrain() {
        runTest("滞回：平滑电流 < −100mA 持续 ≥15s 才成立") {
            var monitor = ChargerPowerMonitor()
            monitor.record(sample(0, mA: -1350))
            monitor.record(sample(5, mA: -1350))
            monitor.record(sample(10, mA: -1350))
            XCTAssertFalse(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 10)),
                           "持续 10s < 15s，不成立")

            monitor.record(sample(15, mA: -1350))
            monitor.record(sample(20, mA: -1350))
            XCTAssertTrue(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 20)),
                          "持续 20s ≥ 15s，成立")
        }

        runTest("滞回：14s 不成立 / 15s 成立（边界）") {
            var monitor = ChargerPowerMonitor()
            for index in 0..<4 {
                monitor.record(sample(TimeInterval(index * 5), mA: -1350))
            }
            XCTAssertFalse(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 14)),
                           "14s < 15s，边界下沿不成立")
            XCTAssertTrue(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 15)),
                          "15s ≥ 15s，边界上沿成立")
        }

        runTest("滞回：瞬时尖刺不成立（噪声底 0 与 −1350 交替）") {
            var monitor = ChargerPowerMonitor()
            monitor.record(sample(0, mA: 0))
            monitor.record(sample(5, mA: 0))
            monitor.record(sample(10, mA: 0))
            monitor.record(sample(15, mA: -1350))
            XCTAssertFalse(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 15)),
                           "单个尖刺样本不够 15s")
        }

        runTest("滞回：−50mA 的噪声不成立（阈值 −100mA）") {
            var monitor = ChargerPowerMonitor()
            for index in 0..<6 {
                monitor.record(sample(TimeInterval(index * 5), mA: -50))
            }
            XCTAssertFalse(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 25)),
                           "噪声级负电流不算持续放电")
        }
    }

    private func testHysteresisClear() {
        runTest("滞回退出：平滑回到 ≥ −20mA 并持续满 30s 才清除（EMA 有滞后）") {
            var monitor = ChargerPowerMonitor()
            for index in 0..<8 {
                monitor.record(sample(TimeInterval(index * 5), mA: -1350))
            }
            XCTAssertTrue(monitor.isSustainedDrain(now: Date(timeIntervalSince1970: 35)))

            // 恢复供电后（mA=0）窗口内的中位数要等旧样本移出 60s 窗口才翻转，
            // 所以清除点晚于「开始充电」的时刻 —— 这正是滞回要的效果。
            for step in 0..<24 {
                monitor.record(sample(TimeInterval(40 + step * 5), mA: 0))
            }
            XCTAssertFalse(monitor.isSustainedClear(now: Date(timeIntervalSince1970: 120)),
                           "恢复后只稳定了 20s（< 30s）")
            XCTAssertTrue(monitor.isSustainedClear(now: Date(timeIntervalSince1970: 140)),
                          "平滑值稳定到 −20mA 以上且持续 ≥30s")
        }
    }

    private func testPromptKind() {
        runTest("归因：实际输入 <1W → 未在供电；≥1W → 功率不足；nil → 未在供电") {
            XCTAssertEqual(ChargerPowerMonitor.promptKind(inputWatts: 0.5), .notSupplying)
            XCTAssertEqual(ChargerPowerMonitor.promptKind(inputWatts: 0), .notSupplying)
            XCTAssertEqual(ChargerPowerMonitor.promptKind(inputWatts: nil), .notSupplying)
            XCTAssertEqual(ChargerPowerMonitor.promptKind(inputWatts: 10.5), .insufficient)
            XCTAssertEqual(ChargerPowerMonitor.promptKind(inputWatts: 1), .insufficient,
                           "1W 边界归功率不足")
        }
    }

    private func testPromptDue() {
        runTest("提示时机：插电 90s 边界（89s 不提示 / 90s 允许提示）") {
            XCTAssertEqual(ChargerPowerMonitor.settleSeconds, 90)
            XCTAssertFalse(ChargerPowerMonitor.promptDue(episodeAge: 89, sustainedDrain: true),
                           "89s 还在观测期")
            XCTAssertTrue(ChargerPowerMonitor.promptDue(episodeAge: 90, sustainedDrain: true),
                          "90s 且持续放电成立才允许提示")
            XCTAssertFalse(ChargerPowerMonitor.promptDue(episodeAge: 120, sustainedDrain: false),
                           "持续放电不成立不提示")
        }
    }

    private func testSmoothedSeries() {
        runTest("平滑序列：末尾值与样本数一致，缺电流样本跳过") {
            var monitor = ChargerPowerMonitor()
            monitor.record(sample(0, mA: -1350))
            monitor.record(sample(5, mA: -1350))
            monitor.record(sample(10, mA: -1350))
            let series = monitor.smoothedSeries()
            XCTAssertEqual(series.count, 3)
            XCTAssertEqualWithAccuracy(series.last?.milliamps ?? 0, -1350, accuracy: 0.001)

            var missing = ChargerPowerMonitor()
            missing.record(sample(0, mA: nil))
            XCTAssertTrue(missing.smoothedSeries().isEmpty, "读不到电流时不出平滑值")
            XCTAssertNil(missing.smoothedAmperage())
        }
    }
}
