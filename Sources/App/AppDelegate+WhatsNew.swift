//
//  AppDelegate+WhatsNew.swift
//  BatKill
//
//  One-shot update overview window (v0.2.9, AC-901~905). Two scenarios share
//  the same window and view (`WhatsNewView`):
//    - Scenario A: first launch after an update → show this version's notes
//      once, remember `lastShownOverviewVersion`.
//    - Scenario B: a newer remote version is found (auto check after 30s or
//      manual check from the title bar) → show the remote version's notes
//      once per remote version, remember `lastNotifiedRemoteVersion`.
//  Layout / copy authority: `versions/v0.2.9/product/design-spec.md` and
//  `product/update-notes-matrix.md`.
//

import AppKit
import SwiftUI

extension AppDelegate {

    // MARK: - Memory keys (UserDefaults, com.batkill.app)

    /// Keys persisted for the one-shot de-duplication.
    enum WhatsNewKeys {
        static let lastShownOverviewVersion = "lastShownOverviewVersion"
        static let lastNotifiedRemoteVersion = "lastNotifiedRemoteVersion"
    }

    /// Scenario A: post-update overview, 2s after launch (design-spec §4 Q2).
    /// Never touches the network — built-in notes are bundled, so an offline
    /// launch still shows the window (AC-905).
    func maybeShowPostUpdateOverview() {
        let current = versionChecker.currentVersion
        let lastShown = UserDefaults.standard.string(forKey: WhatsNewKeys.lastShownOverviewVersion)
        guard UpdateNotes.shouldShowPostUpdate(current: current, lastShown: lastShown) else {
            logger("[WhatsNew] post-update skipped: v\(current) already shown")
            return
        }
        logger("[WhatsNew] post-update shown for v\(current)")
        showWhatsNewWindow(version: current,
                           mode: .updated,
                           notes: UpdateNotes.notes(forVersion: current),
                           fallbackBody: nil)
    }

    /// Scenario B: a newer remote version was found.
    /// - Parameter remote: the remote version string (no "v" prefix).
    /// - Parameter force: true for a user-initiated manual check — the user
    ///   asked, so the window shows even if that remote version was already
    ///   notified before. Automatic checks pass false and respect the
    ///   per-version de-duplication (AC-902).
    func maybeShowUpdateAvailable(remote: String, force: Bool) {
        let current = versionChecker.currentVersion
        if !force {
            let lastNotified = UserDefaults.standard.string(
                forKey: WhatsNewKeys.lastNotifiedRemoteVersion)
            guard UpdateNotes.shouldNotifyUpdate(remote: remote,
                                                 current: current,
                                                 lastNotified: lastNotified) else {
                logger("[WhatsNew] update notice skipped: v\(remote) already notified")
                return
            }
        }
        logger("[WhatsNew] update available shown for v\(remote) (force=\(force))")
        showWhatsNewWindow(version: remote,
                           mode: .available,
                           notes: UpdateNotes.notes(forVersion: remote),
                           fallbackBody: versionChecker.latestReleaseNotes)
    }

    // MARK: - Window lifecycle

    /// Presents the overview window, replacing any instance already on screen
    /// (design-spec §4: at most one window; A and B never stack).
    func showWhatsNewWindow(version: String,
                            mode: WhatsNewView.Mode,
                            notes: LocalizedUpdateNotes?,
                            fallbackBody: String?) {
        // A window that is on screen has been seen by the user, so replacing it
        // counts as closing it: record its version first (design-spec §3
        // invariant 1, AC-901/902). Without this, scenario A replaced by
        // scenario B never records `lastShownOverviewVersion` and pops up again
        // on the next launch.
        recordWhatsNewShown()
        closeWhatsNewWindowWithoutRecording()

        let view = WhatsNewView(
            lm: localizationManager,
            version: version,
            mode: mode,
            notes: notes,
            fallbackBody: fallbackBody,
            onUpdate: { [weak self] in
                guard let self else { return }
                self.recordWhatsNewShown()
                self.closeWhatsNewWindowWithoutRecording()
                self.updater.downloadAndInstall()
            },
            onClose: { [weak self] in
                self?.closeWhatsNewWindow()
            }
        )

        let hostingController = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hostingController)
        window.title = localizationManager.translate("What's New", "更新内容")
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        activateApp()

        whatsNewWindow = window
        whatsNewMode = mode
        whatsNewVersion = version
        installWhatsNewKeyMonitor()
    }

    /// Binds ⌘W to closing the overview window. BatKill is an accessory app
    /// (`LSUIElement`) with no main menu, so AppKit never installs the
    /// standard Close key equivalent and ⌘W would silently do nothing
    /// (v0.2.9, AC-904).
    private func installWhatsNewKeyMonitor() {
        removeWhatsNewKeyMonitor()
        whatsNewKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.whatsNewWindow,
                  NSApp.keyWindow === window,
                  event.modifierFlags.contains(.command),
                  event.charactersIgnoringModifiers?.lowercased() == "w" else { return event }
            self.closeWhatsNewWindow()
            return nil
        }
    }

    /// Removes the ⌘W monitor (idempotent).
    func removeWhatsNewKeyMonitor() {
        guard let monitor = whatsNewKeyMonitor else { return }
        NSEvent.removeMonitor(monitor)
        whatsNewKeyMonitor = nil
    }

    /// Closes the window and records the version as shown (button paths).
    func closeWhatsNewWindow() {
        recordWhatsNewShown()
        closeWhatsNewWindowWithoutRecording()
    }

    /// Records the shown version for the window's current mode so the same
    /// version is never announced again (AC-901/902). Idempotent.
    func recordWhatsNewShown() {
        guard let version = whatsNewVersion, let mode = whatsNewMode else { return }
        let key = mode == .updated
            ? WhatsNewKeys.lastShownOverviewVersion
            : WhatsNewKeys.lastNotifiedRemoteVersion
        UserDefaults.standard.set(UpdateNotes.normalize(version), forKey: key)
        logger("[WhatsNew] recorded \(key)=\(UpdateNotes.normalize(version))")
        whatsNewVersion = nil
        whatsNewMode = nil
    }

    /// Tears the window down without touching the memory keys (used when
    /// replacing an existing window and right after an explicit record).
    func closeWhatsNewWindowWithoutRecording() {
        removeWhatsNewKeyMonitor()
        guard let window = whatsNewWindow else { return }
        whatsNewWindow = nil
        window.delegate = nil
        window.close()
        // A manual check that ended by showing the overview is finished when
        // the window goes away; release the title-bar lock so the next click
        // is accepted (AC-903).
        if isManualUpdateInFlight {
            finishManualUpdateFlow()
        }
    }
}
