//  UpdateNotesTests.swift
//  BatKill Tests
//
//  Tests for the one-shot update overview gating (v0.2.9, AC-901~905):
//  the built-in bilingual notes table and the two pure presentation
//  predicates. No network, no UserDefaults, no UI involved.

import Foundation

final class UpdateNotesTests: TestCase {
    let name = "UpdateNotesTests"

    func setUp() {}
    func tearDown() {}

    func run() {
        testNormalize()
        testTable()
        testTableParity()
        testShouldShowPostUpdate()
        testShouldNotifyUpdate()
        testFallbackCopy()
    }

    // MARK: - Version normalization

    func testNormalize() {
        runTest("normalize：去掉 v 前缀，无前缀原样返回") {
            XCTAssertEqual(UpdateNotes.normalize("v0.2.9"), "0.2.9")
            XCTAssertEqual(UpdateNotes.normalize("0.2.9"), "0.2.9")
            XCTAssertEqual(UpdateNotes.normalize("v"), "")
        }
    }

    // MARK: - Built-in table (authority: update-notes-matrix.md)

    func testTable() {
        runTest("内置摘要：v0.3.0 命中（当前版本三组 2/2/3）") {
            let notes = UpdateNotes.notes(forVersion: "v0.3.0")
            XCTAssertTrue(notes != nil, "v0.3.0 应在内置表内")
            XCTAssertEqual(notes?.zh.added.count, 2)
            XCTAssertEqual(notes?.zh.improved.count, 2)
            XCTAssertEqual(notes?.zh.fixed.count, 3)
            XCTAssertEqual(notes?.en.added.count, 2)
            XCTAssertEqual(notes?.en.improved.count, 2)
            XCTAssertEqual(notes?.en.fixed.count, 3)
        }

        runTest("内置摘要：v0.2.9 命中，v 前缀同样命中") {
            let notes = UpdateNotes.notes(forVersion: "v0.2.9")
            XCTAssertTrue(notes != nil)
            XCTAssertEqual(notes?.zh.fixed.count, 4, "v0.2.9 修复组 4 条（BUG-013/014/015·016/017）")
            XCTAssertEqual(notes?.en.fixed.count, 4, "v0.2.9 修复组英文 4 条")
        }

        runTest("内置摘要：v0.2.8 命中（历史版本可在概览里回看）") {
            let notes = UpdateNotes.notes(forVersion: "v0.2.8")
            XCTAssertTrue(notes != nil, "v0.2.8 应在内置表内")
            XCTAssertEqual(notes?.zh.fixed.count, 3, "v0.2.8 修复组 3 条（BUG-010/011/012）")
        }

        runTest("内置摘要：未收录版本返回 nil（交由 body / 通用文案兜底）") {
            XCTAssertTrue(UpdateNotes.notes(forVersion: "0.0.1") == nil)
            XCTAssertTrue(UpdateNotes.notes(forVersion: "9.9.9") == nil)
        }
    }

    func testTableParity() {
        runTest("内置摘要：每个版本中英三组条数一一对应") {
            for (version, notes) in UpdateNotes.table {
                XCTAssertEqual(notes.zh.added.count, notes.en.added.count,
                               "\(version) 新增组中英条数不一致")
                XCTAssertEqual(notes.zh.improved.count, notes.en.improved.count,
                               "\(version) 优化组中英条数不一致")
                XCTAssertEqual(notes.zh.fixed.count, notes.en.fixed.count,
                               "\(version) 修复组中英条数不一致")
            }
        }

        runTest("内置摘要：键已规范化（表键不带 v 前缀）") {
            for key in UpdateNotes.table.keys {
                XCTAssertFalse(key.hasPrefix("v"), "表键不应带 v 前缀：\(key)")
            }
        }

        runTest("内置摘要：条目文案非空且无首尾空格") {
            for (version, notes) in UpdateNotes.table {
                for item in notes.zh.added + notes.zh.improved + notes.zh.fixed
                    + notes.en.added + notes.en.improved + notes.en.fixed {
                    XCTAssertFalse(item.isEmpty, "\(version) 存在空条目")
                    XCTAssertEqual(item, item.trimmingCharacters(in: .whitespacesAndNewlines),
                                   "\(version) 条目含首尾空白：\(item)")
                }
            }
        }
    }

    // MARK: - Scenario A (AC-901)

    func testShouldShowPostUpdate() {
        runTest("场景A：从未记录 → 展示") {
            XCTAssertTrue(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: nil))
        }

        runTest("场景A：记录为空串 → 视为从未记录") {
            XCTAssertTrue(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: ""))
        }

        runTest("场景A：同版本已展示过 → 不再展示") {
            XCTAssertFalse(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: "0.2.9"))
            XCTAssertFalse(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: "v0.2.9"))
        }

        runTest("场景A：当前版本更高 → 展示（依次循环）") {
            XCTAssertTrue(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: "0.2.8"))
            XCTAssertTrue(UpdateNotes.shouldShowPostUpdate(current: "0.3.0", lastShown: "0.2.99"))
        }

        runTest("场景A：当前版本更低（降级）→ 不展示") {
            XCTAssertFalse(UpdateNotes.shouldShowPostUpdate(current: "0.2.8", lastShown: "0.2.9"))
        }

        // AC-905: a corrupt memory value cannot be compared, so it is treated
        // as "never shown" — the window appears at most once and is then
        // rewritten with a clean version string.
        runTest("场景A：记忆键为脏数据 → 视为从未展示过（弹一次）") {
            XCTAssertTrue(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: "garbage"))
            XCTAssertTrue(UpdateNotes.shouldShowPostUpdate(current: "0.2.9", lastShown: "v."))
        }
    }

    // MARK: - Scenario B (AC-902)

    func testShouldNotifyUpdate() {
        runTest("场景B：远端不更新 → 不提示") {
            XCTAssertFalse(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.9", current: "0.2.9", lastNotified: nil))
            XCTAssertFalse(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.8", current: "0.2.9", lastNotified: nil))
        }

        runTest("场景B：远端更新且从未提示 → 提示") {
            XCTAssertTrue(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.9", current: "0.2.8", lastNotified: nil))
            XCTAssertTrue(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.9", current: "0.2.8", lastNotified: ""))
        }

        runTest("场景B：同一远端版本已提示过 → 不再提示（含 v 前缀差异）") {
            XCTAssertFalse(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.9", current: "0.2.8", lastNotified: "0.2.9"))
            XCTAssertFalse(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.9", current: "0.2.8", lastNotified: "v0.2.9"))
            XCTAssertFalse(UpdateNotes.shouldNotifyUpdate(
                remote: "v0.2.9", current: "0.2.8", lastNotified: "0.2.9"))
        }

        runTest("场景B：提示过旧版、出现更新版 → 仍然提示（依次循环）") {
            XCTAssertTrue(UpdateNotes.shouldNotifyUpdate(
                remote: "0.2.10", current: "0.2.8", lastNotified: "0.2.9"))
            XCTAssertTrue(UpdateNotes.shouldNotifyUpdate(
                remote: "0.3.0", current: "0.2.9", lastNotified: "0.2.9"))
        }
    }

    // MARK: - Generic fallback (AC-905)

    func testFallbackCopy() {
        runTest("通用兜底文案：中英均非空且互不相同") {
            XCTAssertFalse(UpdateNotes.genericFallbackZh.isEmpty)
            XCTAssertFalse(UpdateNotes.genericFallbackEn.isEmpty)
            XCTAssertTrue(UpdateNotes.genericFallbackZh != UpdateNotes.genericFallbackEn)
        }
    }
}
