//  ChargerPowerProbeTests.swift
//  BatKill Tests
//
//  Tests for the v0.2.7 charger power probe (CHANGE-085 / CHANGE-086,
//  AC-701~AC-704):
//    - `ChargerPowerFormat` rounding + "-" placeholder rules (never 0W)
//    - immediate sample + single 5s refresh, cancellation via generation
//    - battery power never samples, zero/unreadable values become "-"

import Foundation

/// Stub power profile so the probe never touches IOKit in tests.
private final class StubPowerReader: PowerProfileReading {
    var external: Bool
    var input: Double?
    var rated: Double?
    private(set) var inputReads = 0

    init(external: Bool = true, input: Double? = 30, rated: Double? = 65) {
        self.external = external
        self.input = input
        self.rated = rated
    }

    func currentPowerWatts() -> Double? {
        inputReads += 1
        return input
    }

    func chargerWatts() -> Double? { rated }

    func isExternalConnected() -> Bool { external }
}

/// Captures scheduled work so tests fire the 5s refresh manually.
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
        testImmediateSampleAndSingleRefresh()
        testRefreshUpdatesReading()
        testStopCancelsQueuedRefresh()
        testBatteryNeverSamples()
        testRepeatedStartKeepsOnlyLatestRefresh()
        testZeroReadingShowsPlaceholder()
        testRatedWattageMissingDegrades()
    }

    // MARK: - Formatting (pure)

    private func testWattsFormatting() {
        runTest("ChargerPowerFormat：整数不带小数位") {
            XCTAssertEqual(ChargerPowerFormat.watts(30), "30W")
            XCTAssertEqual(ChargerPowerFormat.watts(65), "65W")
        }

        runTest("ChargerPowerFormat：一位小数与四舍五入") {
            XCTAssertEqual(ChargerPowerFormat.watts(29.96), "30W", "0.1W 精度四舍五入到整数")
            XCTAssertEqual(ChargerPowerFormat.watts(30.54), "30.5W")
            XCTAssertEqual(ChargerPowerFormat.watts(30.005), "30W")
        }

        runTest("ChargerPowerFormat：未取到值显示 - 占位（不显示 0W）") {
            XCTAssertEqual(ChargerPowerFormat.watts(nil), "-")
            XCTAssertEqual(ChargerPowerFormat.watts(0), "-", "0W 代表尚未采样，不是真的零功率")
            XCTAssertEqual(ChargerPowerFormat.watts(-1), "-", "异常负值同样按未知处理")
            XCTAssertEqual(ChargerPowerFormat.placeholder, "-")
        }
    }

    private func testTextFormatting() {
        runTest("ChargerPowerFormat：实际输入 / 额定") {
            let reading = ChargerPowerReading(inputWatts: 52.896, ratedWatts: 65)
            XCTAssertEqual(ChargerPowerFormat.text(for: reading), "52.9W / 65W")
        }

        runTest("ChargerPowerFormat：两侧独立降级为 -") {
            XCTAssertEqual(
                ChargerPowerFormat.text(for: ChargerPowerReading(inputWatts: 45.2, ratedWatts: nil)),
                "45.2W / -")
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
            refreshDelay: ChargerPowerProbe.refreshDelay,
            scheduler: { delay, work in spy.schedule(delay, work) }
        )
        return (probe, spy)
    }

    private func testImmediateSampleAndSingleRefresh() {
        runTest("ChargerPowerProbe：start 立即采样且只排一次 5s 刷新") {
            let reader = StubPowerReader(input: 52.896, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertNotNil(probe.reading, "出现即应有值")
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 52.896, accuracy: 0.0001)
            XCTAssertEqual(probe.reading?.ratedWatts ?? -1, 65, "额定功率应被读取")
            XCTAssertEqual(spy.delays.count, 1, "只允许一次刷新")
            XCTAssertEqual(spy.delays.first ?? 0, ChargerPowerProbe.refreshDelay)
            XCTAssertEqual(ChargerPowerProbe.refreshDelay, 5, "AC-702 固定 5s")
            XCTAssertEqual(reader.inputReads, 1, "start 只读一次")
        }
    }

    private func testRefreshUpdatesReading() {
        runTest("ChargerPowerProbe：5s 刷新读取最新实时值") {
            let reader = StubPowerReader(input: 30, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            reader.input = 45.2
            spy.fire(0)

            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 45.2, accuracy: 0.0001)
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "45.2W / 65W")
            } else {
                XCTAssertNotNil(probe.reading, "刷新后应有读数")
            }
            XCTAssertEqual(reader.inputReads, 2, "立即一次 + 刷新一次")
        }
    }

    private func testStopCancelsQueuedRefresh() {
        runTest("ChargerPowerProbe：stop 后已排队的刷新作废") {
            let reader = StubPowerReader(input: 30, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            probe.stop()
            XCTAssertNil(probe.reading, "stop 应清空显示")

            reader.input = 60
            spy.fire(0)
            XCTAssertNil(probe.reading, "面板关闭后不得回写陈旧值")
            XCTAssertEqual(reader.inputReads, 1, "stop 后不再采样")
        }
    }

    private func testBatteryNeverSamples() {
        runTest("ChargerPowerProbe：电池供电不采样、不显示（AC-703）") {
            let reader = StubPowerReader(external: false, input: 30, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()

            XCTAssertNil(probe.reading, "电池态不应有值")
            XCTAssertEqual(reader.inputReads, 0, "电池态不读功耗")
            XCTAssertEqual(spy.delays.count, 1, "仍排一次刷新（保持时序一致）")

            reader.external = true
            reader.input = 12.5
            spy.fire(0)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 12.5, accuracy: 0.0001,
                                       "接电后刷新应取到值")
        }
    }

    private func testRepeatedStartKeepsOnlyLatestRefresh() {
        runTest("ChargerPowerProbe：重复 start 只有最新刷新生效") {
            let reader = StubPowerReader(input: 10, rated: 65)
            let (probe, spy) = makeProbe(reader)
            probe.start()
            probe.start()
            XCTAssertEqual(spy.delays.count, 2, "两次 start 各排一次")

            reader.input = 99
            spy.fire(0)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 10, accuracy: 0.0001,
                                       "旧令牌的刷新必须作废")

            spy.fire(1)
            XCTAssertEqualWithAccuracy(probe.reading?.inputWatts ?? -1, 99, accuracy: 0.0001,
                                       "最新令牌的刷新应生效")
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

            // 5s 后实时值就绪 → 占位被真实值替换
            reader.input = 52.896
            spy.fire(0)
            if let reading = probe.reading {
                XCTAssertEqual(ChargerPowerFormat.text(for: reading), "52.9W / 65W")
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

    private func testRatedWattageMissingDegrades() {
        runTest("ChargerPowerProbe：无额定功率仍显示实际输入") {
            let reader = StubPowerReader(input: 30, rated: nil)
            let (probe, _) = makeProbe(reader)
            probe.start()

            XCTAssertNotNil(probe.reading, "应有读数")
            guard let reading = probe.reading else { return }
            XCTAssertNil(reading.ratedWatts)
            XCTAssertEqual(ChargerPowerFormat.text(for: reading), "30W / -")
        }
    }
}
