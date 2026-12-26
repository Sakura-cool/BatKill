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
        runTest("功率门控：65W 接 67W 推荐 → 不算不足（推荐值是快充口径，不是运行下限）") {
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 65, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 100, recommendedWatts: 67))
        }

        runTest("功率门控：96W 接 140W → 不到一半才算不足") {
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 30, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 96, recommendedWatts: 140),
                           "96W 已达 140W 推荐的 69%，不再判不足")
        }

        runTest("功率门控：阈值 = 推荐×50%（33W 不足 / 34W 充足；69W 不足 / 70W 充足）") {
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 33, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 34, recommendedWatts: 67))
            XCTAssertTrue(chargerIsInsufficient(ratedWatts: 69, recommendedWatts: 140))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 70, recommendedWatts: 140))
            // 0 值 / 负值不得误判为「功率不足」（读不到归等待态处理）。
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: 0, recommendedWatts: 67))
            XCTAssertFalse(chargerIsInsufficient(ratedWatts: -1, recommendedWatts: 67))
        }

        runTest("功率未确认：读到 <5W 或未读到 → 暂缓（不判为功率不足）") {
            XCTAssertTrue(chargerPowerUnconfirmed(inputWatts: 0))
            XCTAssertTrue(chargerPowerUnconfirmed(inputWatts: 0.004), "0.004W 会显示成 0.00W")
            XCTAssertTrue(chargerPowerUnconfirmed(inputWatts: 4.9))
            XCTAssertFalse(chargerPowerUnconfirmed(inputWatts: 5), "5W 起视为已确认")
            XCTAssertFalse(chargerPowerUnconfirmed(inputWatts: 13.755))
            XCTAssertTrue(chargerPowerUnconfirmed(inputWatts: nil), "读不到也要等，不能盲目恢复")
        }

        runTest("功率未确认：电池在放电才算「充电器未在供电」（负电流）") {
            XCTAssertTrue(batteryIsDraining(amperageMilliamps: -1250), "插着适配器却在放电")
            XCTAssertTrue(batteryIsDraining(amperageMilliamps: -120))
            XCTAssertFalse(batteryIsDraining(amperageMilliamps: -50), "0 附近属噪声，不判放电")
            XCTAssertFalse(batteryIsDraining(amperageMilliamps: 0))
            XCTAssertFalse(batteryIsDraining(amperageMilliamps: 1500), "正在充电不是放电")
            XCTAssertFalse(batteryIsDraining(amperageMilliamps: nil), "读不到不判放电（不误拦）")
        }

        runTest("门控判据用总功率：≥5W 且未放电才放行，放电一律未在供电") {
            // 入参是总功率（单充电器即握手 AdapterDetails.Watts，多充电器为
            // IPDInputPower 汇总），不是实时 SystemPowerIn。
            XCTAssertEqual(chargerHoldReason(inputWatts: nil, amperageMilliamps: nil), .chargerPowerUnread)
            XCTAssertEqual(chargerHoldReason(inputWatts: nil, amperageMilliamps: -834), .chargerPowerUnread,
                           "连握手功率都读不到时不说「未在供电」")
            XCTAssertEqual(chargerHoldReason(inputWatts: 0.004, amperageMilliamps: nil), .chargerPowerPending)
            XCTAssertEqual(chargerHoldReason(inputWatts: 4.5, amperageMilliamps: 0), .chargerPowerPending,
                           "握手不到 5W 且没放电 → 只是等待，不下断言")
            XCTAssertEqual(chargerHoldReason(inputWatts: 4.5, amperageMilliamps: -834), .chargerNotSupplying)
            XCTAssertEqual(chargerHoldReason(inputWatts: 65, amperageMilliamps: -824), .chargerNotSupplying,
                           "握手 65W 但电池在放电 = 插着没供电（真机 23:51 场景）")
            XCTAssertEqual(chargerHoldReason(inputWatts: 65, amperageMilliamps: nil), .chargerPowerPending,
                           "握手 65W 但电流未知 → 等待观察，拿到电流详情再决定")
            XCTAssertNil(chargerHoldReason(inputWatts: 65, amperageMilliamps: 1500),
                         "握手 65W 且已知在充电 → 放行")
            XCTAssertNil(chargerHoldReason(inputWatts: 65, amperageMilliamps: 0),
                         "握手 65W 且已知不在放电（0mA）→ 放行")
            XCTAssertNil(chargerHoldReason(inputWatts: 5, amperageMilliamps: -50),
                         "5W 边界算够用；-50mA 是噪声容差，不算放电")
        }

        runTest("等待态：只有「等待」类原因随读数变化，读取失败不算等待态") {
            XCTAssertTrue(isChargerPowerWaitReason(.chargerPowerUnread))
            XCTAssertTrue(isChargerPowerWaitReason(.chargerPowerPending))
            XCTAssertTrue(isChargerPowerWaitReason(.chargerNotSupplying))
            XCTAssertFalse(isChargerPowerWaitReason(.chargerPowerReadFailed),
                           "读取失败不写「在等什么」，但每 5s 仍自动重判（AC-808④）")
            XCTAssertFalse(isChargerPowerWaitReason(.insufficientCharger))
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
                           "充电器功率不足，2 个应用恢复暂缓")
            // 功率未确认是「等待」而非「不足」：文案不得下断言。
            XCTAssertEqual(gatePausedExplanation(reason: .chargerPowerPending, count: 2, translate: zhCopy),
                           "正在读取充电器功率，2 个应用恢复暂缓")
            XCTAssertFalse(gatePausedExplanation(reason: .chargerPowerPending, count: 2, translate: zhCopy)
                            .contains("功率不足"), "未读到时不能说功率不足")
            // 插着适配器却在放电：这是「未在供电」，与「功率不足」「正在读取」都不同。
            XCTAssertEqual(gatePausedExplanation(reason: .chargerNotSupplying, count: 2, translate: zhCopy),
                           "充电器未在供电，2 个应用恢复暂缓")
            XCTAssertFalse(gatePausedExplanation(reason: .chargerNotSupplying, count: 2, translate: zhCopy)
                            .contains("功率不足"), "实测无输入时不要说成功率不足")
        }

        runTest("门控文案：读不到功率 → 只说未读取，不说功率不足") {
            let text = gatePausedExplanation(reason: .chargerPowerUnread, count: 2, translate: zhCopy)
            XCTAssertEqual(text, "暂未读取到充电器充电功率，2 个应用暂缓恢复")
            XCTAssertFalse(text.contains("功率不足"), "没有读数就不能断言功率不足")
        }

        runTest("门控文案：读取失败 → 暂停恢复，读数恢复可用即自动重判（不要求重插）") {
            XCTAssertEqual(gatePausedExplanation(reason: .chargerPowerReadFailed, count: 2, translate: zhCopy),
                           "充电器功率读取失败，2 个应用暂停恢复")
            XCTAssertEqual(gatePausedNextStep(reason: .chargerPowerReadFailed, translate: zhCopy),
                           "待重新读到可用功率后再进行判定")
        }

        runTest("门控文案：第二行只给 4 个原因（未读取 / 正在读取 / 读取失败 / 功率不足）") {
            XCTAssertEqual(gatePausedNextStep(reason: .chargerPowerUnread, translate: zhCopy),
                           "待读取到功率后再进行判定")
            XCTAssertEqual(gatePausedNextStep(reason: .chargerPowerPending, translate: zhCopy),
                           "待读取到电量变化信息后再进行判定")
            // CHANGE-103：功率不足是结论，但给一条可执行的下一步（换大功率充电器）。
            XCTAssertEqual(gatePausedNextStep(reason: .insufficientCharger, translate: zhCopy),
                           "更换更大功率的充电器后将自动恢复")
            for reason in [RestoreGateReason.lowBattery, .paused, .contactIssue,
                           .chargerNotSupplying] {
                XCTAssertNil(gatePausedNextStep(reason: reason, translate: zhCopy))
            }
        }

        runTest("门控文案：不再出现「将在接电时恢复」的承诺句") {
            for reason in [RestoreGateReason.lowBattery, .paused, .contactIssue,
                           .insufficientCharger, .chargerPowerPending, .chargerNotSupplying,
                           .chargerPowerUnread, .chargerPowerReadFailed] {
                let text = gatePausedExplanation(reason: reason, count: 5, translate: zhCopy)
                XCTAssertFalse(text.contains("将在接电时恢复"),
                               "受约束时不得承诺自动恢复")
                // 等待类原因用「恢复暂缓 / 暂缓恢复」，其余用「暂停恢复」，
                // 三者都不得承诺恢复。
                XCTAssertTrue(text.contains("暂停恢复") || text.contains("恢复暂缓")
                                || text.contains("暂缓恢复"),
                              "门控文案要说明恢复未进行：\(text)")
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
