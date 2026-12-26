//  ChargerPowerProbeTests.swift
//  BatKill Tests
//
//  Tests for the v0.2.7 charger power probe (CHANGE-085/086/087,
//  AC-701~AC-704):
//    - `ChargerPowerFormat` rounding + "-" placeholder rules (never 0W)
//    - 1s re-sampling cycle that runs only while started, with cancellation
//    - battery power never reads the profile

import Foundation

/// Stub power profile so the probe never touches IOKit in tests.
private final class StubPowerReader: PowerProfileReading {
    var external: Bool
    var input: Double?
    var rated: Double?
    /// Total charger power; the popover's weak-charger hint judges this
    /// (CHANGE-105), so the stub can report several adapters adding up.
    var total: Double?
    private(set) var inputReads = 0
    private(set) var externalChecks = 0

    init(external: Bool = true, input: Double? = 30, rated: Double? = 65,
         total: Double? = 65) {
        self.external = external
        self.input = input
        self.rated = rated
        self.total = total
    }

    func currentPowerWatts() -> Double? {
        inputReads += 1
        return input
    }

    func chargerWatts() -> Double? { rated }

    func isExternalConnected() -> Bool {
        externalChecks += 1
        return external
    }

    /// Unused by the probe; present to satisfy the protocol (AC-808).
    func batteryAmperageMilliamps() -> Double? { nil }

    func totalInputWatts() -> Double? { total }
}

/// Captures scheduled work so tests drive the 1s ticks manually.
private final class SchedulerSpy {
    private(set) var delays: [TimeInterval] = []
    private(set) var works: [() -> Void] = []

    func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        delays.append(delay)
        works.append(work)
    }

    func fire(_ index: Int) {
        works[index]()
    }
}

final class ChargerPowerProbeTests: TestCase {
    let name = "ChargerPowerProbeTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testWattsFormatting()
        testTextFormatting()
        testImmediateSampleThenOneSecondTicks()
        testTicksKeepUpdatingReading()
        testStopCancelsQueuedTick()
        testBatteryNeverSamples()
        testRepeatedStartKeepsOnlyLatestCycle()
        testZeroReadingShowsPlaceholder()
        testSubCentReadingShowsPlaceholder()
        testRatedWattageMissingDegrades()
        testTotalWattsTracksChargers()
    }

    // MARK: - Formatting (pure)

    private func testWattsFormatting() {
        runTest("ChargerPowerFormat.delivered：实时输入保留 0.01W 精度") {
            XCTAssertEqual(ChargerPowerFormat.delivered(26.937), "26.94W", "两位小数四舍五入")
            XCTAssertEqual(ChargerPowerFormat.delivered(30), "30.00W", "实时值固定两位小数")
            XCTAssertEqual(ChargerPowerFormat.delivered(29.96), "29.96W")
            XCTAssertEqual(ChargerPowerFormat.delivered(0.005), "0.01W", "0.01W 级变化可见")
        }

        runTest("ChargerPowerFormat.rated：整数不带小数位") {
            XCTAssertEqual(ChargerPowerFormat.rated(30), "30W")
            XCTAssertEqual(ChargerPowerFormat.rated(65), "65W")
            XCTAssertEqual(ChargerPowerFormat.rated(30.54), "30.5W", "额定最多一位小数")
            XCTAssertEqual(ChargerPowerFormat.rated(30.005), "30W")
        }

        runTest("ChargerPowerFormat：未取到值显示 - 占位（不显示 0W）") {
            XCTAssertEqual(ChargerPowerFormat.delivered(nil), "-")
            XCTAssertEqual(ChargerPowerFormat.delivered(0), "-", "0W 代表尚未采样，不是真的零功率")
            XCTAssertEqual(ChargerPowerFormat.delivered(-1), "-", "异常负值同样按未知处理")
            XCTAssertEqual(ChargerPowerFormat.rated(nil), "-")
            XCTAssertEqual(ChargerPowerFormat.rated(0), "-")
            XCTAssertEqual(ChargerPowerFormat.placeholder, "-")
        }
    }

    private func testTextFormatting() {
        runTest("ChargerPowerFormat：实际输入（0.01W） / 额定") {
            let reading = ChargerPowerReading(inputWatts: 26.937, ratedWatts: 65)
            XCTAssertEqual(ChargerPowerFormat.text(for: reading), "26.94W / 65W")
        }

        runTest("ChargerPowerFormat：两侧独立降级为 -") {
            XCTAssertEqual(
                ChargerPowerFormat.text(for: ChargerPowerReading(inputWatts: 45.2, ratedWatts: nil)),
                "45.20W / -")
            XCTAssertEqual(
                ChargerPowerFormat.text(for: ChargerPowerReading(inputWatts: nil, ratedWatts: 65)),
                "- / 65W")
            XCTAssertEqual(
                ChargerPowerFormat.text(for: ChargerPowerReading(inputWatts: nil, ratedWatts: nil)),
                "- / -")
            XCTAssertEqual(ChargerPowerFormat.text(for: .unknown), "- / -")
        }
    }

    // MARK: - Sampling (probe)

    private func makeProbe(_ reader: StubPowerReader) -> (ChargerPowerProbe, SchedulerSpy) {
        let spy = SchedulerSpy()
        let probe = ChargerPowerProbe(
            reader: reader,
            interval: ChargerPowerProbe.sampleInterval,
            scheduler: { delay, work in spy.schedule(delay, work) }
        )
        return (probe, spy)
    }

    private func testImmediateSampleThenOneSecondTicks() {
        runTest("ChargerPowerProbe：start 立即采样，随后按 1s 排队（AC-702）") {
            let reader = StubPowerReader(input: 52.896, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertEqual(ChargerPowerProbe.sampleInterval, 1, "采样间隔固定 1s")
            XCTAssertNotNil(probe.reading, "出现即应有值")
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 52.896, accuracy: 0.0001)
            XCTAssertEqual(probe.reading?.ratedWatts ?? -1, 65, "额定功率应被读取")
            XCTAssertEqual(spy.delays.count, 1, "先排一个 1s tick")
            XCTAssertEqual(spy.delays.first ?? 0, 1)
            XCTAssertEqual(reader.inputReads, 1, "start 只读一次")
        }
    }

    private func testTicksKeepUpdatingReading() {
        runTest("ChargerPowerProbe：每秒重新采样，读数持续刷新") {
            let reader = StubPowerReader(input: 30, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            reader.input = 45.2
            spy.fire(0)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 45.2, accuracy: 0.0001)
            XCTAssertEqual(spy.delays.count, 2, "tick 后应继续排下一个")

            reader.input = 61.7
            spy.fire(1)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 61.7, accuracy: 0.0001)
            XCTAssertEqual(spy.delays.count, 3)
            XCTAssertTrue(spy.delays.allSatisfy { $0 == 1 }, "每个 tick 的间隔都必须是 1s")
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "61.70W / 65W")
            }
            XCTAssertEqual(reader.inputReads, 3, "立即一次 + 两次 tick")
        }
    }

    private func testStopCancelsQueuedTick() {
        runTest("ChargerPowerProbe：stop 后已排队的 tick 作废（弹窗关闭不再采样）") {
            let reader = StubPowerReader(input: 30, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            probe.stop()
            XCTAssertNil(probe.reading, "stop 应清空显示")

            reader.input = 60
            spy.fire(0)
            XCTAssertNil(probe.reading, "面板关闭后不得回写陈旧值")
            XCTAssertEqual(reader.inputReads, 1, "stop 后不再采样")
            XCTAssertEqual(spy.delays.count, 1, "stop 后不再排队")
        }
    }

    private func testBatteryNeverSamples() {
        runTest("ChargerPowerProbe：电池供电不读功耗、不显示（AC-703）") {
            let reader = StubPowerReader(external: false, input: 30, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertNil(probe.reading, "电池态不应有值")
            XCTAssertEqual(reader.inputReads, 0, "电池态不读功耗")

            reader.external = true
            reader.input = 12.5
            spy.fire(0)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 12.5, accuracy: 0.0001,
                                       "接电后下一个 tick 应取到值")
        }
    }

    private func testRepeatedStartKeepsOnlyLatestCycle() {
        runTest("ChargerPowerProbe：重复 start 只有最新周期生效") {
            let reader = StubPowerReader(input: 10, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()
            probe.start()
            XCTAssertEqual(spy.delays.count, 2, "两次 start 各排一个 tick")

            reader.input = 99
            spy.fire(0)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 10, accuracy: 0.0001,
                                       "旧令牌的 tick 必须作废")
            XCTAssertEqual(spy.delays.count, 2, "旧周期不得继续排队")

            spy.fire(1)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 99, accuracy: 0.0001,
                                       "最新周期的 tick 应生效")
        }
    }

    /// CHANGE-094: a few milliwatts render as "0.00W", which reads as "no
    /// power"; the probe must show the placeholder instead.
    private func testSubCentReadingShowsPlaceholder() {
        runTest("ChargerPowerProbe：读到 0.004W → 显示 - 占位（CHANGE-094）") {
            let reader = StubPowerReader(input: 0.004, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertNil(probe.reading?.inputWatts, "低于 0.01W 精度按未就绪处理")
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "- / 65W")
            }

            reader.input = 13.755
            spy.fire(0)
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "13.76W / 65W")
            }
            probe.stop()
        }
    }

    private func testZeroReadingShowsPlaceholder() {
        runTest("ChargerPowerProbe：刚插入读到 0W → 显示 - / 65W（CHANGE-086）") {
            let reader = StubPowerReader(input: 0, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertNotNil(probe.reading, "接电时始终发布读数（占位也发布）")
            XCTAssertNil(probe.reading?.inputWatts, "0W 归一为未知，不得当成零功率")
            XCTAssertEqual(probe.reading?.ratedWatts ?? -1, 65)
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "- / 65W")
            }

            // 下一个 1s tick 拿到实时值 → 占位被替换
            reader.input = 52.896
            spy.fire(0)
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "52.90W / 65W")
            }
        }

        runTest("ChargerPowerProbe：完全读不到（nil）同样显示占位") {
            let reader = StubPowerReader(external: true, input: nil, rated: nil)
            let (probe, _) = makeProbe(reader)
            probe.start()
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "- / -")
            } else {
                XCTAssertNotNil(probe.reading, "接电时应有占位读数")
            }
        }
    }

    private func testTotalWattsTracksChargers() {
        runTest("ChargerPowerProbe：采样发布总功率，电池态/停止后清空（CHANGE-105）") {
            let reader = StubPowerReader(input: 30, rated: 65, total: 95)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertEqualWithAccuracy(probe.totalWatts ?? -1, 95, accuracy: 0.0001,
                                       "两个充电器时应发布汇总功率，而不是单枚额定")
            reader.total = 30
            spy.fire(0)
            XCTAssertEqualWithAccuracy(probe.totalWatts ?? -1, 30, accuracy: 0.0001,
                                       "每次采样都重新读取总功率")

            reader.external = false
            spy.fire(1)
            XCTAssertNil(probe.totalWatts, "电池态清空，提示行随之消失")

            reader.external = true
            spy.fire(2)
            probe.stop()
            XCTAssertNil(probe.totalWatts, "面板关闭后清空，不留陈旧提示")
        }
    }

    private func testRatedWattageMissingDegrades() {
        runTest("ChargerPowerProbe：无额定功率仍显示实际输入") {
            let reader = StubPowerReader(input: 30, rated: nil)
            let (probe, _) = makeProbe(reader)
            probe.start()

            XCTAssertNotNil(probe.reading, "应有读数")
            guard let reading = probe.reading else { return }
            XCTAssertNil(reading.ratedWatts)
            XCTAssertEqual(ChargerPowerFormat.text(for: reading), "30.00W / -")
        }
    }
}
