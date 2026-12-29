//  TestMain.swift
//  BatKill Tests
//
//  Main entry point for the test executable.
//  Registers all test cases and runs them.

import Foundation

// MARK: - Test Main Entry Point

@main
struct TestMain {
    static func main() {
        // Register all test cases
        TestRunner.register("AppItemTests") { AppItemTests() }
        TestRunner.register("AppListerTests") { AppListerTests() }
        TestRunner.register("FanPresetTests") { FanPresetTests() }
        TestRunner.register("FanCurveTests") { FanCurveTests() }
        TestRunner.register("ThresholdStoreTests") { ThresholdStoreTests() }
        TestRunner.register("RefreshIntervalStoreTests") { RefreshIntervalStoreTests() }
        TestRunner.register("RefreshIntervalTests") { RefreshIntervalTests() }
        TestRunner.register("HardwareModelsTests") { HardwareModelsTests() }
        TestRunner.register("LocalizationTests") { LocalizationTests() }
        TestRunner.register("ExtensionsTests") { ExtensionsTests() }
        TestRunner.register("BatteryOptimizationTests") { BatteryOptimizationTests() }
        TestRunner.register("LoggerTests") { LoggerTests() }
        TestRunner.register("HardwareMonitorTests") { HardwareMonitorTests() }
        TestRunner.register("ProcessRunnerTests") { ProcessRunnerTests() }
        TestRunner.register("FanInstallManagerTests") { FanInstallManagerTests() }
        TestRunner.register("FanControllerTests") { FanControllerTests() }
        TestRunner.register("CLIFanWriterTests") { CLIFanWriterTests() }
        TestRunner.register("UpdaterTests") { UpdaterTests() }
        TestRunner.register("TemperatureReadingTests") { TemperatureReadingTests() }
        TestRunner.register("ProcessKillerTests") { ProcessKillerTests() }
        TestRunner.register("RestoreSchedulerTests") { RestoreSchedulerTests() }
        TestRunner.register("SystemLoadReaderTests") { SystemLoadReaderTests() }
        TestRunner.register("SystemCoreProtectionTests") { SystemCoreProtectionTests() }
        TestRunner.register("ChargerPowerProbeTests") { ChargerPowerProbeTests() }
        TestRunner.register("ChargerPortReaderTests") { ChargerPortReaderTests() }
        TestRunner.register("ChargerAdapterSelectorTests") { ChargerAdapterSelectorTests() }
        TestRunner.register("ChargerPowerDispatchTests") { ChargerPowerDispatchTests() }
        TestRunner.register("ChargerPowerMonitorTests") { ChargerPowerMonitorTests() }
        TestRunner.register("RecommendedChargerTests") { RecommendedChargerTests() }
        TestRunner.register("UpdateNotesTests") { UpdateNotesTests() }

        // Run all tests
        TestRunner.runAll()

        // Exit with appropriate code
        if TestResults.shared.allPassed {
            exit(0)
        } else {
            exit(1)
        }
    }
}
