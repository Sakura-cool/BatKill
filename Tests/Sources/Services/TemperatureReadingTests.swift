//  TemperatureReadingTests.swift
//  BatKill Tests
//
//  Tests for SMC temperature decoding (CHANGE-020 test coverage).

import Foundation

final class TemperatureReadingTests: TestCase {
    let name = "TemperatureReadingTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        runTest("sp78 类型解码（主数据格式）") {
            // 70.0°C = 0x46 * 256 + 0x00 → bytes [0x46, 0x00]
            let temp = decodeSMCTemperature(bytes: [0x46, 0x00], dataType: HardwareMonitor.sp78Type)
            XCTAssertEqualWithAccuracy(temp, 70.0, accuracy: 0.01, "sp78: 0x4600 = 70.0")
        }

        runTest("sp78 负温度解码") {
            // -1.0°C = Int16(-256) >> ... sp78: 0xFF00 = -1.0
            let temp = decodeSMCTemperature(bytes: [0xFF, 0x00], dataType: HardwareMonitor.sp78Type)
            XCTAssertEqualWithAccuracy(temp, -1.0, accuracy: 0.01, "sp78: 0xFF00 = -1.0")
        }

        runTest("fds 类型解码（/4 缩放）") {
            // 5000 RPM-ish sensor value: 0x1388 / 4 = 1250.0
            let temp = decodeSMCTemperature(bytes: [0x13, 0x88], dataType: HardwareMonitor.fdsType)
            XCTAssertEqualWithAccuracy(temp, 1250.0, accuracy: 0.01, "fds: 0x1388 / 4 = 1250.0")
        }

        runTest("fpe2 类型解码（/64 缩放）") {
            // 0x0A00 / 64 = 40.0
            let temp = decodeSMCTemperature(bytes: [0x0A, 0x00], dataType: HardwareMonitor.fpe2Type)
            XCTAssertEqualWithAccuracy(temp, 40.0, accuracy: 0.01, "fpe2: 0x0A00 / 64 = 40.0")
        }

        runTest("flt 类型解码（Float32）") {
            var bytes = [UInt8](repeating: 0, count: 4)
            let value: Float32 = 36.5
            withUnsafeBytes(of: value) { bytes.replaceSubrange(0..<4, with: $0) }
            let temp = decodeSMCTemperature(bytes: bytes, dataType: HardwareMonitor.fltType)
            XCTAssertEqualWithAccuracy(temp, 36.5, accuracy: 0.01, "flt: Float32 直读")
        }

        runTest("默认 raw/256 解码（未知类型）") {
            // 0x1000 / 256 = 16.0
            let temp = decodeSMCTemperature(bytes: [0x10, 0x00], dataType: 0xDEADBEEF)
            XCTAssertEqualWithAccuracy(temp, 16.0, accuracy: 0.01, "默认 /256")
        }

        runTest("短字节返回 0（防御）") {
            let temp = decodeSMCTemperature(bytes: [0x46], dataType: HardwareMonitor.sp78Type)
            XCTAssertEqual(temp, 0, "不足 2 字节返回 0")
        }

        // MARK: - BUG-017: architecture-neutral maxCPUTemp

        runTest("maxCPUTemp：Apple Silicon 名称（P-Core / Die）取最热，聚合行不参与") {
            let sensors = [
                TemperatureSensor(key: "Tp01", name: "CPU P-Core 1", temperature: 62.5, category: .cpu),
                TemperatureSensor(key: "Tp0E", name: "CPU Die", temperature: 70.5, category: .cpu),
                TemperatureSensor(key: "Tp0B", name: "CPU E-Core Aggregate", temperature: 99.0, category: .cpu)
            ]
            XCTAssertEqualWithAccuracy(HardwareMonitor.maxCPUTemp(from: sensors), 70.5, accuracy: 0.01,
                                       "Apple Silicon：不应被 E-Core Aggregate 的假高值带偏")
        }

        runTest("maxCPUTemp：Intel 名称（CPU Package / CPU Core N）不再恒为 0") {
            let sensors = [
                TemperatureSensor(key: "TCPU", name: "CPU Package", temperature: 58.0, category: .cpu),
                TemperatureSensor(key: "TC0C", name: "CPU Core 0", temperature: 65.0, category: .cpu),
                TemperatureSensor(key: "TG0P", name: "GPU Package", temperature: 44.0, category: .gpu)
            ]
            XCTAssertEqualWithAccuracy(HardwareMonitor.maxCPUTemp(from: sensors), 65.0, accuracy: 0.01,
                                       "Intel：修复前名字前缀过滤只认 CPU P-Core → 0")
        }

        runTest("maxCPUTemp：合成聚合行即使数值畸高也排除") {
            let sensors = [
                TemperatureSensor(key: "TC0C", name: "CPU Core 0", temperature: 50.0, category: .cpu),
                TemperatureSensor(key: "AGG_P", name: "CPU Core Aggregate", temperature: 120.0, category: .cpu)
            ]
            XCTAssertEqualWithAccuracy(HardwareMonitor.maxCPUTemp(from: sensors), 50.0, accuracy: 0.01)
        }

        runTest("maxCPUTemp：无 CPU 传感器 → 0（不崩、不猜）") {
            let sensors = [TemperatureSensor(key: "TG0D", name: "GPU Die", temperature: 55.0, category: .gpu)]
            XCTAssertEqual(HardwareMonitor.maxCPUTemp(from: sensors), 0)
            XCTAssertEqual(HardwareMonitor.maxCPUTemp(from: []), 0)
        }

        runTest("coreAggregateLabel：聚合行按架构命名（P-Core / Core / 无）") {
            XCTAssertEqual(HardwareMonitor.coreAggregateLabel(for: ["CPU P-Core 1", "CPU E-Core 1"]), "P-Core")
            XCTAssertEqual(HardwareMonitor.coreAggregateLabel(for: ["CPU Package", "CPU Core 0"]), "Core")
            XCTAssertNil(HardwareMonitor.coreAggregateLabel(for: ["CPU Package", "GPU Die"]))
            XCTAssertNil(HardwareMonitor.coreAggregateLabel(for: []))
        }
    }
}
