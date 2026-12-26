//  ProcessKiller+Restore.swift
//  BatKill
//
//  Batch restore entry point, split out of ProcessKiller.swift to keep that
//  file under the SwiftLint `file_length` limit (v0.2.8). Behaviour is
//  unchanged: this is a pure move of `restoreKilledApps` into an extension.
//  The sequential path lives in RestoreScheduler.swift, the single-app path
//  stays in ProcessKiller.swift.

import Foundation

extension ProcessKiller {
    // MARK: - Restore (Public API)

    /// Restores ALL apps in the persisted kill list (auto on AC, or manual).
    /// Runs on a background thread; clears the restore list on completion.
    func restoreKilledApps(using apps: [AppItem], context: LogContext? = nil, completion: (() -> Void)? = nil) {
        let ctx = context ?? LogContext(name: "restoreKilledApps")
        // S4: one restore at a time; reject a concurrent start (no overlap).
        guard !isRestoring else {
            logger("restoreKilledApps: 恢复已在进行，忽略重复启动")
            completion?()
            return
        }
        // Union of killed apps (relaunch) and suspended apps (SIGCONT resume);
        // never both in one list, but robust against stale entries. Preserves
        // the pending list's order (AC-603 / S3).
        let paths = orderedRestorePaths(killedRestorePaths, suspendedPaths)
        guard !paths.isEmpty else {
            ctx.log("没有需要恢复的应用")
            DispatchQueue.main.async { completion?() }
            return
        }
        ctx.log("开始批量恢复 \(paths.count) 个应用")

        // Manual batch entry (UI "Bulk Quick Restore"): ignore auto gate/pause
        // (AC-608/AC-618). Progress fields drive the shared RestoreProgressRow.
        manualRestoreOverride = true
        restoreCancelled = false
        let session = restoreSession + 1
        restoreSession = session
        isRestoring = true
        // S3: preserve a held low-battery gate; the completion keeps it intact.
        if restoreGateState != .delayedLowBattery {
            restoreGateState = .restoring
        }
        restoreTotal = paths.count
        restoreDone = 0

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var restoredNames: [String] = []
            var restoredIds: [String] = []

            for (i, appId) in paths.enumerated() {
                // Batch loop has no wait points; honor cancel + stale-run stop (S4).
                if self.restoreCancelled || self.restoreSession != session { break }
                let name = self.displayName(for: appId, using: apps)
                DispatchQueue.main.async {
                    self.restorePhase = .restoring(name: name)
                    self.nextRestoreName = name
                }
                let restoreCtx = ctx.child("restoreSingle")
                if let restoredName = self.restoreSingleApp(appId, using: apps) {
                    restoredNames.append(restoredName)
                    restoredIds.append(appId)
                    restoreCtx.log("恢复 \(restoredName) 成功")
                    // Dynamic badge/pending count (真机反馈): same per-app drop
                    // as the sequential path so the badge counts down live.
                    DispatchQueue.main.async {
                        self.removePending(appId)
                    }
                } else {
                    restoreCtx.log("恢复 \(appId) 失败")
                    if !isRestorablePath(appId, in: apps) {
                        // BUG-010: drop records no strategy can ever restore so
                        // the pending count can reach zero.
                        restoreCtx.log("清除不可恢复记录: \(appId)")
                        DispatchQueue.main.async { self.clearUnrestorablePath(appId) }
                    }
                }
                DispatchQueue.main.async {
                    self.restoreDone = i + 1
                }
            }

            ctx.complete(success: true, extra: "\(restoredNames.count)/\(paths.count) 成功")

            DispatchQueue.main.async {
                if !restoredIds.isEmpty {
                    // Clear restored ids from both the relaunch and resume sets.
                    var remainingKilled = self.killedRestorePaths
                    remainingKilled.removeAll { restoredIds.contains($0) }
                    self.killedRestorePaths = remainingKilled
                    var remainingSuspended = self.suspendedPaths
                    remainingSuspended.removeAll { restoredIds.contains($0) }
                    self.suspendedPaths = remainingSuspended
                }
                // A stale sequence (superseded by a newer start) must not clobber
                // the newer run's state; its list cleanup above is still applied.
                guard self.restoreSession == session else {
                    completion?()
                    return
                }
                self.restoreCount += restoredNames.count
                let wasCancelled = self.restoreCancelled
                self.restoreCancelled = false
                self.manualRestoreOverride = false
                self.isRestoring = false
                self.restorePhase = .idle
                self.nextRestoreName = nil
                // Preserve an externally-set low-battery gate (AC-617).
                if self.restoreGateState != .delayedLowBattery { self.restoreGateState = (wasCancelled || restoredIds.isEmpty) ? .idle : .completed }
                self.restoreTotal = 0
                self.restoreDone = 0
                if !restoredNames.isEmpty && !wasCancelled {
                    self.postRestoreNotification(mode: .batch, count: restoredNames.count)
                }
                completion?()
            }
        }
    }
}
