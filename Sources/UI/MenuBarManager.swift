//  MenuBarManager.swift
//  BatKill
//
//  Manages the NSStatusItem (menu-bar icon), the popover panel that appears
//  on left-click, the right-click context menu, badge rendering with a
//  red count overlay, and brief tooltip notifications under the menu bar.
//
//  This is the lowest-level UI layer of BatKill. It has no knowledge of
//  SwiftUI environment objects — it receives views via setPopoverContent()
//  and receives badge updates via updateBadge().
//
//  Architecture:
//    - Created once by AppDelegate.applicationDidFinishLaunching()
//    - Owns the NSStatusItem and an NSPanel-based popover
//    - Routes left-click to togglePopover(), right-click to showContextMenu()
//    - Badge rendering is done via CoreGraphics into an NSImage
//    - Notifications are rendered as a borderless NSPanel positioned below
//      the status-item button
//
//  Popover approach:
//    Uses a custom NSPanel (not NSPopover) for the popover, manually
//    positioned below the status-item button. This avoids NSPopover's
//    unreliable positioning across macOS versions — the panel is placed
//    directly using the button's window frame in screen coordinates.
//    A local event monitor detects clicks outside the panel to dismiss it.

import Cocoa
import SwiftUI

/// One button on a brief notification (v0.3.0 AC-1013).
struct BriefNotificationAction {
    /// Button title (already localized).
    let title: String
    /// Runs when the button is clicked; the panel closes first.
    let handler: () -> Void
}

// MARK: - Menu Bar Manager

/// Manages the NSStatusItem (menu-bar icon), popover panel, badge rendering,
/// and context menu for the BatKill menu-bar agent.
final class MenuBarManager: NSObject, ObservableObject {

    /// The system status item pinned to the menu bar.
    private let statusItem: NSStatusItem

    /// Stored SwiftUI view, set once at launch.
    private var popoverView: (any View)?

    /// The popover panel and its hosting controller, created lazily on first
    /// click and destroyed on close. Keeping either alive while hidden causes
    /// AppKit to run display-cycle layout passes on the SwiftUI hierarchy.
    private var popoverPanel: NSPanel?
    private var hostingController: NSHostingController<AnyView>?

    /// Monitors clicks outside the popover panel to dismiss it.
    private var eventMonitor: Any?

    /// KVO on the hosting controller's `preferredContentSize`: keeps the panel
    /// the size of its content as the popover's copy grows and shrinks.
    private var contentSizeObservation: NSKeyValueObservation?

    /// Lightweight re-measure poll while the panel is open (BUG-012 /
    /// CHANGE-110). `preferredContentSize` does not reliably emit KVO
    /// notifications when the SwiftUI content changes (verified on-device:
    /// the content gained a gate explanation plus a second button and no
    /// notification fired), so the panel would keep the size it had when
    /// opened and clip the new copy. The poll calls the idempotent
    /// `fitPopoverToContent` (early-returns when the size is unchanged) and
    /// is invalidated in `closePopoverPanel`.
    private var contentResizeTimer: Timer?

    /// Content size the panel had when it was last fitted. Reused for the
    /// first frame of the next open so the panel does not flash at a stale
    /// (too short) height before SwiftUI reports its layout.
    private var lastContentSize: NSSize = .zero

    // ──────────────────────────────────────────────
    // MARK: - Rapid Click Detection (Debug Toggle)
    // ──────────────────────────────────────────────

    /// Timestamps of recent left-clicks for rapid-click detection.
    private var clickTimestamps: [Date] = []

    /// Number of clicks required to toggle debug logging.
    private let requiredClicks = 5

    /// Time window (seconds) within which clicks must occur.
    private let clickWindow: TimeInterval = 2.0

    /// Callback invoked when rapid-click gesture is detected.
    var onRapidClickDetected: (() -> Void)?

    /// Called when the popover panel is closed and destroyed. Lets owners stop
    /// work that only matters while the panel is visible — e.g. the charger
    /// power probe must not sample while the popover is closed (v0.2.7
    /// CHANGE-087).
    var onPopoverClose: (() -> Void)?

    // ──────────────────────────────────────────────
    // MARK: - Init
    // ──────────────────────────────────────────────

    /// Creates the status item and configures the button to receive
    /// both left and right mouse events. The popover panel is NOT created
    /// here — it is created lazily on the first left-click.
    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        setupButton()
    }

    /// Configures the status-item button with the SF Symbol icon and
    /// action handler. Sets up left+right click routing.
    private func setupButton() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "bolt.batteryblock", accessibilityDescription: "BatKill")
        button.action = #selector(handleClick)
        button.target = self
        // Receive both left and right clicks
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    // ──────────────────────────────────────────────
    // MARK: - Popover Content
    // ──────────────────────────────────────────────

    /// Stores the SwiftUI view for later use. The `NSHostingController` is
    /// NOT created here — it is created lazily in `togglePopover()` when the
    /// popover is shown and destroyed when it closes. This avoids AppKit
    /// display-cycle layout overhead on the SwiftUI hierarchy while the
    /// popover is hidden.
    func setPopoverContent<V: View>(_ view: V) {
        popoverView = view
    }

    // ──────────────────────────────────────────────
    // MARK: - Click Routing
    // ──────────────────────────────────────────────

    @objc private func handleClick() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            recordClick()
            togglePopover()
        }
    }

    /// Records a left-click timestamp and checks for rapid-click gesture.
    private func recordClick() {
        let now = Date()
        clickTimestamps.append(now)

        // Remove clicks outside the time window
        clickTimestamps = clickTimestamps.filter { now.timeIntervalSince($0) <= clickWindow }

        // Check if we have enough clicks within the window
        if clickTimestamps.count >= requiredClicks {
            clickTimestamps.removeAll()
            onRapidClickDetected?()
        }
    }

    // ──────────────────────────────────────────────
    // MARK: - Panel Popover (window-based, not NSPopover)
    // ──────────────────────────────────────────────

    /// Shows or hides the popover panel, anchored directly below the
    /// status-item button using screen coordinates. The NSPanel and
    /// NSHostingController are created on first show and destroyed on
    /// close to avoid AppKit display-cycle overhead while hidden.
    @objc func togglePopover() {
        guard let button = statusItem.button else { return }

        if let panel = popoverPanel, panel.isVisible {
            closePopoverPanel()
        } else {
            showPopoverPanel(from: button)
        }
    }

    /// Creates (if needed) and shows the popover panel positioned just
    /// below the status-item button.
    private func showPopoverPanel(from button: NSButton) {
        guard let view = popoverView else { return }

        // ── Lazily create the panel ──
        if popoverPanel == nil {
            let panel = NSPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.level = .statusBar
            panel.hasShadow = true
            panel.isMovable = false
            panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]

            // ── Popover background (system popover material + adaptive border) ──
            let effectView = PopoverBackgroundView(frame: .zero)
            panel.contentView = effectView

            // ── Host the SwiftUI view on top of the vibrancy ──
            let hosting = NSHostingController(rootView: AnyView(view))
            // The controller must publish its SwiftUI layout, otherwise
            // `preferredContentSize` stays `(0, 0)` forever and the panel
            // keeps whatever `fittingSize` measured before the first layout
            // (260×175) — the copy was clipped and drawn off-centre
            // (真机 2026-12-27).
            hosting.sizingOptions = [.preferredContentSize]
            hosting.view.wantsLayer = true
            effectView.addSubview(hosting.view)
            hostingController = hosting

            // Size the panel from the SwiftUI view's fitting size, then keep it
            // in step: the popover content grows/shrinks with the power state
            // (a gate explanation plus its second line appears, a restore
            // progress bar replaces the summary), and a size fixed at creation
            // clipped the new copy (真机 2026-12-27 反馈：充电状态及时变、下面的
            // 文案与窗口大小不跟着变).
            let contentSize = initialPopoverContentSize(for: hosting)
            // Order matters: the background must reach its final frame *before*
            // the hosting view gets its own. Resizing a superview with a
            // flexible-mask subview applies the whole delta to that subview, so
            // setting the hosting frame first doubled it (260×175 → 520×350,
            // content rendered 2× and off-centre — 真机 2026-12-27).
            effectView.frame = NSRect(origin: .zero, size: contentSize)
            effectView.autoresizingMask = [.width, .height]
            // No flexible mask on the hosted view: the panel syncs its frame
            // explicitly in `fitPopoverToContent`, and a flexible mask makes
            // AppKit add the superview's delta to the subview a second time.
            hosting.view.autoresizingMask = []
            hosting.view.frame = NSRect(origin: .zero, size: contentSize)
            panel.setContentSize(contentSize)
            debugLog("[Popover] create effect=\(effectView.frame.size) hosting=\(hosting.view.frame.size)")
            observePopoverContentSize(hosting: hosting)

            popoverPanel = panel

            // ── Event monitor: close on click outside (global) ──
            eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self = self,
                      let panel = self.popoverPanel,
                      panel.isVisible,
                      let button = self.statusItem.button,
                      let btnWindow = button.window
                else { return }

                let screenPoint = NSEvent.mouseLocation

                // Don't close if click is on the status item button itself
                let btnFrame = btnWindow.frame
                let isOnButton = btnFrame.contains(screenPoint)
                let isOnPanel = panel.frame.contains(screenPoint)

                if !isOnButton && !isOnPanel {
                    DispatchQueue.main.async {
                        self.closePopoverPanel()
                    }
                }
            }
        }

        guard let panel = popoverPanel else { return }

        // ── Position the panel just below the status-item button ──
        if let buttonWindow = button.window {
            let btnFrame = buttonWindow.frame   // Screen coordinates of the menu-bar button
            let panelSize = panel.frame.size
            let panelX = btnFrame.midX - panelSize.width / 2
            // btnFrame.minY = bottom edge of the menu bar (top of screen minus menu bar height)
            let panelY = btnFrame.minY - panelSize.height - 6
            panel.setFrameOrigin(NSPoint(x: panelX, y: panelY))
        }

        panel.orderFront(nil)
        panel.makeKey()
        // The panel opened at the size it had last time (or the pre-layout
        // fitting size); once it is on screen SwiftUI reports the real height
        // (a held gate adds an explanation line and a second caption line), so
        // lay the content out and fit the window again on the next pass.
        DispatchQueue.main.async { [weak self] in
            self?.hostingController?.view.layoutSubtreeIfNeeded()
            self?.fitPopoverToContent()
        }
        startContentResizePolling()
    }

    /// Starts the 0.5s re-measure poll that keeps the panel sized to its
    /// content while it is open (BUG-012). See `contentResizeTimer` for why
    /// KVO alone is not enough. The poll is cheap: `fitPopoverToContent`
    /// returns early when the measured size has not changed.
    private func startContentResizePolling() {
        contentResizeTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let hosting = self.hostingController else { return }
            hosting.view.layoutSubtreeIfNeeded()
            self.fitPopoverToContent()
        }
        timer.tolerance = 0.15
        contentResizeTimer = timer
    }

    /// Tracks the SwiftUI view's preferred size and resizes the panel with it,
    /// so the copy is never clipped or left in a stale-sized window. The panel
    /// is repositioned so its top edge stays anchored to the status item.
    private func observePopoverContentSize(hosting: NSHostingController<AnyView>) {
        contentSizeObservation?.invalidate()
        // `preferredContentSize` is the controller's own report of its content
        // size; the panel must follow, otherwise a taller gate state
        // (explanation + second line) is clipped and the window keeps the size
        // it had when it was opened.
        contentSizeObservation = hosting.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
            self?.fitPopoverToContent()
        }
    }

    /// Content size to open the panel with, before SwiftUI has laid out:
    /// the last fitted size when there is one, otherwise the view's fitting
    /// size. Never `(0, 0)`, which would open an empty panel.
    private func initialPopoverContentSize(for hosting: NSHostingController<AnyView>) -> NSSize {
        if lastContentSize.width > 0, lastContentSize.height > 0 { return lastContentSize }
        return measuredPopoverContentSize(for: hosting)
    }

    /// Content size the hosting controller reports for its current layout.
    /// `preferredContentSize` is authoritative once the controller publishes
    /// it (`sizingOptions`); `fittingSize` is the fallback for the pass before
    /// the first layout completes.
    private func measuredPopoverContentSize(for hosting: NSHostingController<AnyView>) -> NSSize {
        let preferred = hosting.preferredContentSize
        if preferred.width > 0, preferred.height > 0 {
            return NSSize(width: preferred.width, height: preferred.height)
        }
        return hosting.view.fittingSize
    }

    /// Fits the panel to the hosting controller's current content size and
    /// re-anchors it. Safe to call repeatedly: it returns early when the size
    /// already matches.
    private func fitPopoverToContent() {
        guard let hosting = hostingController,
              let window = popoverPanel else { return }
        let size = measuredPopoverContentSize(for: hosting)
        debugLog("[Popover] fit preferred=\(hosting.preferredContentSize) size=\(size) window=\(window.frame.size)")
        guard size.width > 0, size.height > 0,
              window.frame.size != size else { return }
        lastContentSize = size
        window.setContentSize(size)
        if let background = window.contentView {
            background.frame = NSRect(origin: .zero, size: size)
        }
        hosting.view.frame = NSRect(origin: .zero, size: size)
        repositionPopoverPanel()
    }

    /// Keeps the popover anchored just below the status-item button after a
    /// content-driven resize (the top edge must not move).
    private func repositionPopoverPanel() {
        guard let panel = popoverPanel,
              let btnWindow = statusItem.button?.window else { return }
        let btnFrame = btnWindow.frame
        panel.setFrameOrigin(NSPoint(x: btnFrame.midX - panel.frame.width / 2,
                                     y: btnFrame.minY - panel.frame.height - 6))
    }

    /// Closes and destroys the popover panel, releasing all resources.
    private func closePopoverPanel() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        contentResizeTimer?.invalidate()
        contentResizeTimer = nil
        popoverPanel?.close()
        popoverPanel = nil
        hostingController = nil
        // Notify the owner so panel-scoped work (e.g. charger power sampling)
        // stops with the panel (v0.2.7 CHANGE-087).
        onPopoverClose?()
    }

    // ──────────────────────────────────────────────
    // MARK: - Right-Click Context Menu
    // ──────────────────────────────────────────────

    /// Displays a context menu below the status-item button with
    /// "Show Window" and "Quit" items.
    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        let showItem = menu.addItem(withTitle: loc("Show Window", "显示窗口"),
                                     action: #selector(showSettingsWindow), keyEquivalent: "")
        showItem.target = self
        let tempItem = menu.addItem(withTitle: loc("Temperature Monitor", "温度监控"),
                                     action: #selector(showTemperatureWindow), keyEquivalent: "")
        tempItem.target = self
        menu.addItem(NSMenuItem.separator())
        let quitItem = menu.addItem(withTitle: loc("Quit", "退出"),
                                     action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp

        let point = NSPoint(x: 0, y: button.bounds.height + 5)
        menu.popUp(positioning: nil, at: point, in: button)
    }

    // ──────────────────────────────────────────────
    // MARK: - Badge Rendering
    // ──────────────────────────────────────────────

    /// Updates the menu-bar icon to show a red badge with the given count.
    /// When count is 0, shows the plain icon without a badge.
    /// Must be called on the main thread.
    private var lastBadgeCount: Int = -1

    func updateBadge(count: Int) {
        guard count != lastBadgeCount else { return }
        lastBadgeCount = count
        debugLog("[MenuBar] 更新角标: \(count)")

        guard let button = statusItem.button else { return }
        button.image = count > 0 ? self.renderBadgedIcon(count: count)
                                 : NSImage(systemSymbolName: "bolt.batteryblock",
                                           accessibilityDescription: "BatKill")
    }

    /// Returns a menu-bar icon with a red badge overlaid at the top-right corner.
    /// The badge shows the count (capped at 99) as white text on a red circle
    /// with a white border for visibility against both light and dark menu bars.
    private func renderBadgedIcon(count: Int) -> NSImage {
        let size = NSSize(width: 26, height: 18)
        let img = NSImage(size: size)

        // Determine if the menu bar is in dark mode for tinting
        let isDark: Bool
        if #available(macOS 14.0, *) {
            isDark = statusItem.button?.effectiveAppearance.name == .darkAqua
        } else {
            isDark = false
        }

        img.lockFocusFlipped(false)
        defer { img.unlockFocus() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return img }

        // ── Base SF Symbol ──
        // Render the bolt.batteryblock icon and tint it based on appearance
        // 取不到 SF Symbol 时退回空白底图，保证角标仍能渲染（不因符号缺失崩溃）
        let base = NSImage(systemSymbolName: "bolt.batteryblock", accessibilityDescription: nil)
            ?? NSImage(size: size)
        var baseRect = CGRect(origin: .zero, size: size)
        if let cg = base.cgImage(forProposedRect: &baseRect, context: nil, hints: nil) {
            ctx.saveGState()
            let tint = isDark ? CGColor(gray: 1, alpha: 0.85) : CGColor(gray: 0.18, alpha: 0.85)
            ctx.setFillColor(tint)
            ctx.clip(to: baseRect, mask: cg)
            ctx.fill(baseRect)
            ctx.restoreGState()
        }

        // ── Badge ──
        // Red circle with white border and white numeric label
        let label = "\(min(count, 99))" as NSString
        let d: CGFloat = 14                     // badge diameter
        let mx: CGFloat = 1                     // outer margin
        let bx = size.width - d - mx
        let by = size.height - d - mx
        let bRect = CGRect(x: bx, y: by, width: d, height: d)

        // Red fill
        ctx.setFillColor(CGColor(red: 1, green: 0.22, blue: 0.18, alpha: 1))
        ctx.fillEllipse(in: bRect)
        // White border
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.85))
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: bRect.insetBy(dx: 0.5, dy: 0.5))

        // White text, integer-aligned for crispness
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let ts = label.size(withAttributes: attrs)
        let tx = round(bx + (d - ts.width) / 2)
        let ty = round(by + (d - ts.height) / 2 - 0.5)
        label.draw(at: NSPoint(x: tx, y: ty), withAttributes: attrs)

        return img
    }

    // ──────────────────────────────────────────────
    // MARK: - Show Settings Window
    // ──────────────────────────────────────────────

    /// Closes the popover panel (if open) and posts the .showSettings
    /// notification to tell AppDelegate to open the settings window.
    @objc func showSettingsWindow() {
        closePopoverPanel()
        NotificationCenter.default.post(name: .showSettings, object: nil)
    }

    /// Closes the popover panel (if open) and posts the .showTemperature
    /// notification to tell AppDelegate to open the temperature window.
    @objc func showTemperatureWindow() {
        closePopoverPanel()
        NotificationCenter.default.post(name: .showTemperature, object: nil)
    }

    // ──────────────────────────────────────────────
    // MARK: - Brief Notification
    // ──────────────────────────────────────────────

    /// Reference to the currently-displayed notification window so it
    /// can be closed before showing a new one.
    private var notificationWindow: NSWindow?

    /// Button handlers of the currently-displayed notification, indexed by the
    /// button's tag (v0.3.0 AC-1013).
    private var notificationActionHandlers: [() -> Void] = []

    /// Shows a brief tooltip-style notification below the menu-bar icon.
    /// The notification is a borderless NSPanel with a dark background
    /// and white text. It auto-dismisses after `duration` seconds.
    /// With `actions` a row of buttons is rendered under the message
    /// (v0.3.0 AC-1013); clicking a button runs its handler and closes the
    /// panel.
    func showBriefNotification(_ message: String, duration: TimeInterval = 10,
                               actions: [BriefNotificationAction] = []) {
        guard let button = statusItem.button else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            self.notificationWindow?.close()
            self.notificationActionHandlers.removeAll()

            let isDark = NSApp.effectiveAppearance.name == .darkAqua
            let label = NSTextField(labelWithString: message)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = isDark ? .white : NSColor(white: 0.13, alpha: 1)
            label.backgroundColor = .clear
            label.isBezeled = false
            label.isEditable = false
            label.alignment = .center
            label.sizeToFit()

            let padding: CGFloat = 12
            let buttonHeight: CGFloat = 22
            let buttonSpacing: CGFloat = 8
            let actionsHeight: CGFloat = actions.isEmpty ? 0 : buttonHeight + 8

            // Buttons are laid out first so the panel is wide enough for them.
            var buttons: [NSButton] = []
            var buttonsWidth: CGFloat = 0
            for action in actions {
                let btn = NSButton(title: action.title, target: self,
                                   action: #selector(self.notificationActionClicked(_:)))
                btn.bezelStyle = .rounded
                btn.font = .systemFont(ofSize: 11, weight: .medium)
                btn.sizeToFit()
                btn.tag = self.notificationActionHandlers.count
                self.notificationActionHandlers.append(action.handler)
                buttons.append(btn)
                buttonsWidth += btn.frame.width + buttonSpacing
            }
            if !buttons.isEmpty { buttonsWidth -= buttonSpacing }

            let contentWidth = max(label.frame.width, buttonsWidth) + padding * 2
            let contentSize = NSSize(
                width: contentWidth,
                height: label.frame.height + padding * 2 + actionsHeight)
            label.frame.origin = NSPoint(x: padding, y: padding + actionsHeight)

            let panel = NSPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.contentView = NSView(frame: NSRect(origin: .zero, size: contentSize))
            panel.contentView?.wantsLayer = true
            panel.contentView?.layer?.cornerRadius = 6
            panel.contentView?.layer?.backgroundColor = (isDark ? NSColor(white: 0.15, alpha: 0.92) : NSColor(white: 0.95, alpha: 0.92)).cgColor
            panel.contentView?.addSubview(label)

            var x = padding
            for btn in buttons {
                btn.frame.origin = NSPoint(x: x, y: padding)
                panel.contentView?.addSubview(btn)
                x += btn.frame.width + buttonSpacing
            }

            panel.contentView?.frame = NSRect(origin: .zero, size: contentSize)
            panel.setContentSize(contentSize)

            if let btnFrame = button.window?.frame {
                let panelX = btnFrame.midX - contentSize.width / 2
                let panelY = btnFrame.minY - contentSize.height - 6
                panel.setFrameOrigin(NSPoint(x: panelX, y: panelY))
            }

            if actions.isEmpty {
                let clickGesture = NSClickGestureRecognizer(target: self, action: #selector(self.notificationClicked))
                panel.contentView?.addGestureRecognizer(clickGesture)
            }

            panel.alphaValue = 0
            panel.orderFront(nil)
            panel.animator().alphaValue = 1
            self.notificationWindow = panel

            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                self?.dismissNotification()
            }
        }
    }

    @objc private func notificationActionClicked(_ sender: NSButton) {
        let index = sender.tag
        let handler = index < notificationActionHandlers.count ? notificationActionHandlers[index] : nil
        dismissNotification()
        handler?()
    }

    @objc private func notificationClicked() {
        dismissNotification()
    }

    private func dismissNotification() {
        guard notificationWindow != nil else { return }
        notificationWindow?.close()
        notificationWindow = nil
    }
}

// Notification.Name extensions are defined centrally in Core/Extensions.swift

/// Popover background: a crisp rounded card that follows the current
/// appearance (light/dark). Uses a near-opaque fill + subtle border so the
/// content reads clearly (no translucent-vibrancy blur that looks washed
/// out against the desktop).
private final class PopoverBackgroundView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()
        // Keep the shadow outside the masked layer (draw on the superview
        // so the rounded card still casts a soft shadow).
        layer?.shadowPath = CGPath(
            roundedRect: bounds.insetBy(dx: 1, dy: 1),
            cornerWidth: 10, cornerHeight: 10, transform: nil)
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 8
        layer?.shadowOffset = .zero
    }

    private func updateColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = (isDark
            ? NSColor(calibratedWhite: 0.11, alpha: 0.98)
            : NSColor(calibratedWhite: 1.0, alpha: 0.98)).cgColor
        layer?.borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.15)
            : NSColor.black.withAlphaComponent(0.10)).cgColor
    }
}
