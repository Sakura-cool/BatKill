//  ChargerPortReaderTests.swift
//  BatKill Tests
//
//  Tests for v0.2.8 CHANGE-099: which port delivers power is only used in the
//  gate log, so the mapping must never invent a name and must stay silent when
//  nothing reports negotiated power.

import Foundation

final class ChargerPortReaderTests: TestCase {
    let name = "ChargerPortReaderTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testNamesTheDeliveringPort()
        testNoNegotiatedPowerResolvesNothing()
        testLargestNegotiatedPowerWins()
        testUnknownLayoutKeepsIndexOnly()
        testLogTextFormatting()
        testPowerEvidenceFallsBackToPort()
    }

    private func entry(_ index: Int, mW: Double?, attach: Int? = 0) -> ChargerPortResolver.PortEntry {
        ChargerPortResolver.PortEntry(index: index, maxPowerMilliwatts: mW, attachCount: attach)
    }

    private let layout = ["USB-C@1", "USB-C@2", "USB-C@3", "MagSafe 3@1"]

    // MARK: - Resolution (pure)

    private func testNamesTheDeliveringPort() {
        runTest("ChargerPortResolver：只有非零协商功率的口算在供电，并映射到口名") {
            let reading = ChargerPortResolver.resolve(
                names: layout,
                entries: [entry(1, mW: 0, attach: 26), entry(2, mW: 0, attach: 13),
                          entry(3, mW: 65000, attach: 8), entry(4, mW: 0, attach: 0)])
            XCTAssertEqual(reading?.index, 3, "第 3 项报告 65000mW")
            XCTAssertEqual(reading?.name, "USB-C@3", "按 PortControllerInfo 顺序取口名")
            XCTAssertEqual(reading?.maxPowerWatts, 65, "mW → W")
        }

        runTest("ChargerPortResolver：MagSafe 供电时同样能对上号") {
            let reading = ChargerPortResolver.resolve(
                names: layout,
                entries: [entry(1, mW: 0), entry(2, mW: 0), entry(3, mW: 0), entry(4, mW: 96000)])
            XCTAssertEqual(reading?.name, "MagSafe 3@1")
            XCTAssertEqual(reading?.maxPowerWatts, 96)
        }
    }

    private func testNoNegotiatedPowerResolvesNothing() {
        runTest("ChargerPortResolver：所有口协商功率为 0 → 不判在供电（不猜口）") {
            XCTAssertNil(ChargerPortResolver.resolve(
                names: layout,
                entries: [entry(1, mW: 0), entry(2, mW: 0), entry(3, mW: 0), entry(4, mW: 0)]),
                "没插充电器时不应给出端口")
            XCTAssertNil(ChargerPortResolver.resolve(names: layout, entries: []), "没有条目时也不猜")
            XCTAssertNil(ChargerPortResolver.resolve(
                names: layout, entries: [entry(1, mW: nil), entry(2, mW: nil)]), "缺字段不当作 0W 供电")
        }
    }

    private func testLargestNegotiatedPowerWins() {
        runTest("ChargerPortResolver：多个口有协商功率时取最大者（切换瞬间的中间态）") {
            let reading = ChargerPortResolver.resolve(
                names: ["USB-C@1", "USB-C@2", "USB-C@3"],
                entries: [entry(1, mW: 5000), entry(2, mW: 0), entry(3, mW: 65000)])
            XCTAssertEqual(reading?.name, "USB-C@3")
        }
    }

    private func testUnknownLayoutKeepsIndexOnly() {
        runTest("ChargerPortResolver：口名数量与条目不一致时只报序号，不硬套名字") {
            let reading = ChargerPortResolver.resolve(
                names: ["USB-C@1"], entries: [entry(1, mW: 0), entry(2, mW: 65000)])
            XCTAssertNil(reading?.name, "布局不确定时不猜口名")
            XCTAssertEqual(reading?.label, "端口 #2")
        }
    }

    // MARK: - Power evidence (gate input)

    private func testPowerEvidenceFallsBackToPort() {
        runTest("chargerPowerEvidence：总功率优先，总功率缺失才用端口协商功率") {
            XCTAssertEqual(chargerPowerEvidence(totalWatts: 65, portWatts: 96), 65,
                           "总和（多适配器相加）覆盖端口值")
            XCTAssertEqual(chargerPowerEvidence(totalWatts: nil, portWatts: 65), 65,
                           "总功率读不到时用端口协商功率补位（CHANGE-100）")
            XCTAssertNil(chargerPowerEvidence(totalWatts: nil, portWatts: nil),
                         "两路都读不到才算未读取")
        }

        runTest("端口协商功率补位后不影响用户口径 ①~⑤ 的判定结构") {
            let portOnly = chargerPowerEvidence(totalWatts: nil, portWatts: 65)
            XCTAssertNil(chargerHoldReason(inputWatts: portOnly, amperageMilliamps: 1200),
                         "≥5W + 已读到电流 + 未放电 → 放行")
            XCTAssertEqual(chargerHoldReason(inputWatts: portOnly, amperageMilliamps: nil),
                           .chargerPowerPending, "≥5W + 电流未知 → 等待观察")
            XCTAssertEqual(chargerHoldReason(inputWatts: portOnly, amperageMilliamps: -1500),
                           .chargerNotSupplying, "放电 → 未在供电（无论功率多大）")
            XCTAssertEqual(chargerHoldReason(inputWatts: portOnly, amperageMilliamps: 1200) == nil, true)
            XCTAssertEqual(chargerHoldReason(inputWatts: chargerPowerEvidence(totalWatts: nil, portWatts: 3),
                                             amperageMilliamps: 1200),
                           .chargerPowerPending, "端口协商 <5W → 正在读取")
            XCTAssertEqual(chargerHoldReason(inputWatts: chargerPowerEvidence(totalWatts: nil, portWatts: nil),
                                             amperageMilliamps: 1200),
                           .chargerPowerUnread, "两路都读不到 → 暂未读取")
        }
    }

    private func testLogTextFormatting() {
        runTest("ChargerPortReading.logText：日志一行带口名与协商功率") {
            let named = ChargerPortReading(index: 3, name: "USB-C@3", maxPowerWatts: 65)
            XCTAssertEqual(named.logText, "供电端口 USB-C@3（协商 65W）")
            let anonymous = ChargerPortReading(index: 2, name: nil, maxPowerWatts: nil)
            XCTAssertEqual(anonymous.logText, "供电端口 #2", "缺字段时退化为序号，不显示 0W，也不重复「端口」")
            let anonymousWithWatts = ChargerPortReading(index: 2, name: nil, maxPowerWatts: 65)
            XCTAssertEqual(anonymousWithWatts.logText, "供电端口 #2（协商 65W）",
                           "口名解析不到但协商功率可读：序号 + 功率，不重复「端口」")
        }
    }
}
