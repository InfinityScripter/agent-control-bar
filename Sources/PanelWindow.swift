import Cocoa
import SwiftUI

// The window the panel lives in.
//
// Not an NSMenu, because a menu cannot be re-laid-out while it is open (Sources/Menu.swift used to
// say so at the top, and docs/motion.md still records what that cost: no accordion, no tab switch,
// no row appearing under a click). Not an NSPopover either — ToolCard.swift already documents why
// that was rejected here: it brings its own light bubble and anchor arrow, foreign against the
// menu material this app is drawn on.
//
// So: the same shape HoverCard already uses — a borderless window at .popUpMenu level over an
// NSVisualEffectView — with the two differences a panel needs and a hover card must not have. It
// takes mouse events, and it can become key, because every control in it is clickable and the
// keyboard shortcuts have to reach somewhere.
final class PanelHostWindow: NSWindow {
    // A borderless window is not key-eligible by default, and without this the switches take
    // clicks but ⌘R, ⌘, and ⌘Q go nowhere and VoiceOver has nothing to focus.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var onCancel: (() -> Void)?
    /// The panel's content while the panel is closed (see closePanel).
    var parkedContent: NSViewController?

    /// Escape, and anything else AppKit routes to cancelOperation. A panel that cannot be
    /// dismissed from the keyboard is a trap for whoever opened it from the keyboard.
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

extension StatusController {

    var panelIsOpen: Bool { panelWindow?.isVisible == true }

    /// A click that lands this soon after the panel closed is the tail of the click that closed
    /// it, not a new request to open.
    private static let reopenGuard: TimeInterval = 0.3

    /// The status item's click. A second click closes, the way a menu would.
    ///
    /// The guard is not defensive programming, it is the whole reason a second click works at all.
    /// Clicking the status item makes the menu bar's own window key, so the panel resigns key and
    /// windowDidResignKey closes it — and only THEN does the button's action arrive here, find a
    /// closed panel, and open it straight back. Without the guard the icon could open the panel
    /// but never close it.
    @objc func togglePanel() {
        if panelIsOpen { closePanel(); handPanelFocusBack(); return }
        // The usual way a second click closes: windowDidResignKey has already closed the panel,
        // so this refusal is where that click ends.
        guard Date().timeIntervalSince1970 - panelClosedAt > Self.reopenGuard else {
            handPanelFocusBack()
            return
        }
        let showLive = panelVisibility.sessions && NSApp.currentEvent?.modifierFlags.contains(.option) == true
        if showLive {
            let rows = panelSessions(now: Date().timeIntervalSince1970).rows
            if let target = LiveSessionSearch.attentionTarget(in: rows) {
                let request = UUID()
                quickOpenID = request
                openSession(target.id) { [weak self] in
                    guard let self, self.quickOpenID == request, !self.panelIsOpen else { return }
                    self.openPanel(showLive: true)
                }
                return
            }
        }
        openPanel(showLive: showLive)
    }

    /// `takesFocus` is false only for the panel that opens by itself on the first launch: it must
    /// not take the keyboard from whatever the person is typing in.
    func openPanel(showLive: Bool = false, takesFocus: Bool = true) {
        quickOpenID = nil
        // Opening the panel is the moment the picture gets looked at, so it is the moment to
        // notice it has gone stale. Not on EVERY open, though: a check costs about 34 seconds and
        // nearly all of it is `claude mcp list` starting every configured server and waiting for
        // each to answer. Two minutes means a burst of opens costs one check. Without Claude Code
        // its file is never written again, so the age is that of Codex's.
        let checkedAt = (claudeCodeInUse ? mcp : codexMCP).checkedAt
        if !mcpBusy, Date().timeIntervalSince1970 - checkedAt > Self.mcpOpenStaleAfter {
            refreshMCP()
        }
        // Opening is the moment the figures get looked at, so they are asked for afresh — the
        // five-minute timer alone let the panel open on figures up to ten minutes old. pollLimits
        // keeps a burst of opens down to one request.
        pollLimits()
        // Their own five-minute pause rather than the minute: every check starts agy or grok whole,
        // or sends OpenCode's key.
        pollAntigravityLimits(now: Date().timeIntervalSince1970)
        for provider in Provider.limitsOnly.map(\.id) { pollSlowLimits(provider, now: Date().timeIntervalSince1970) }
        checkForUpdate()          // refreshes the update cache for next open (gated to once a day)
        fetchResetOddsIfDue()
        // The verdict from launch is not good enough for the one person looking at an empty tab,
        // or at a hooks warning they may have just fixed from a terminal.
        if HookInstall.checkDueOnOpen(problem: hookHealth.problem != nil, noSessions: sessions.isEmpty,
                                      sinceLastCheck: Date().timeIntervalSince1970 - hookCheckedAt) {
            checkHooks()
        }
        // Branches otherwise refresh only on hook events, so re-read on open (one tiny file read
        // per session) to catch a checkout made while a session sat idle. On open, not on every
        // 2.5 Hz refresh: this walks directories toward the filesystem root.
        board.refreshBranches(freshBranch)

        panelStore.prepareToOpen(showLive: showLive)
        panelStore.refreshUpdateBase()    // the one moment the bundle on disk can have changed
        panelStore.refresh()

        let window = panelWindow ?? makePanelWindow()
        panelWindow = window
        if let content = window.parkedContent {
            window.contentViewController = content
            window.parkedContent = nil
        }
        // Inherit the appearance of the menu bar, not of the app: a window of its own resolves
        // labelColor against NSApp.effectiveAppearance, and the menu bar is not obliged to agree
        // with it — a dark wallpaper turns the bar dark while the system stays light.
        if let button = statusItem.button { window.appearance = button.effectiveAppearance }
        positionPanel(window)
        // Read before this app takes the keyboard, or the answer would be this app. Opened from
        // our own Settings window there is nobody to hand back to, and nil also drops whoever an
        // earlier open remembered.
        let front = NSWorkspace.shared.frontmostApplication
        panelOpenedOver = front?.processIdentifier == getpid() ? nil : front
        if takesFocus {
            // An accessory app is not active, and a panel opened from an inactive app never takes
            // the keyboard — the switches would work and every shortcut would not.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
        startPanelWatch()
        if Motion.enabled, let layer = window.contentView?.layer {
            // It comes out of the status item it belongs to: the offset points back up at the
            // menu bar, so the panel grows downward into view.
            Motion.appear(layer, from: CGPoint(x: 0, y: 8))
        }
    }

    /// Builds the panel before the first click on the icon. SwiftUI's first layout and the pet
    /// sheets took 400 ms of that click, and an open after that takes about 20.
    func preparePanel() {
        guard panelWindow == nil else { return }
        panelStore.refresh()
        let window = makePanelWindow()
        window.contentView?.layoutSubtreeIfNeeded()
        // Parked like a closed panel, so it does no work until it is opened.
        window.parkedContent = window.contentViewController
        window.contentViewController = nil
        panelWindow = window
    }

    func closePanel() {
        quickOpenID = nil
        stopPanelWatch()
        panelClosedAt = Date().timeIntervalSince1970
        mcpSwitchRefusal = nil    // it explained a click made in the panel that is now gone
        guard let window = panelWindow else { return }
        window.orderOut(nil)
        // A closed panel is taken out of its window, not just hidden. An ordered-out window still
        // runs its SwiftUI graph: a pet row's 10 Hz TimelineView goes on rebuilding its body with
        // nothing on screen (measured in isolation: five such rows hidden for 6 s ran their bodies
        // 315 times; the real panel was sampled at 40–80 % of a core for hours, NSHostingView.layout
        // under the display cycle). A hosting view with no window does none of that — 0 body runs
        // in the same test — and keeps its state, so the panel reopens on the history list and the
        // search it was closed on.
        // On the next turn: closePanel runs from the window's own callbacks (Esc, resigning key),
        // and the view handling that event must not leave the window under its own stack frame.
        // A reopen in between keeps its content.
        DispatchQueue.main.async {
            guard !window.isVisible, let content = window.contentViewController else { return }
            window.parkedContent = content
            window.contentViewController = nil
        }
    }

    /// Esc and a second click on the icon close the panel without choosing another app, and an
    /// accessory app has no window to fall back to: the keys would go nowhere until the person
    /// clicked their editor again. Not part of closePanel(): that also runs for a click past the
    /// panel and for a session row, where the focus is already on its way to the app the person
    /// picked and handing it back here would take it from that app.
    func handPanelFocusBack() {
        let previous = panelOpenedOver
        panelOpenedOver = nil     // once per open: Esc followed by a quick click must not repeat it
        guard let previous else {
            // Finder and Spotlight make this app active before the panel opens. Hiding the app
            // returns the keyboard to the one in front before that. Not with Settings, Usage or
            // What's New open: they would go too.
            if NSApp.isActive, !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                NSApp.hide(nil)
            }
            return
        }
        guard PanelFocus.handsBack(appActive: NSApp.isActive,
                                   previousRunning: !previous.isTerminated,
                                   settingsVisible: settingsWindow?.isVisible == true)
        else { return }
        previous.activate(options: [])
    }

    var panelScreen: NSScreen? { statusItem.button?.window?.screen ?? NSScreen.main }

    /// Where the panel hangs: under the status item, right edge aligned with the button's, pulled
    /// back onto the screen when the item sits near a corner. A crowded menu bar can park the item
    /// off-screen entirely (measured at x ≈ −8650 on this machine), and anchoring to that would
    /// put the panel off-screen with it — so an anchor outside the visible frame falls back to the
    /// top-right of the screen the pointer is on.
    private func positionPanel(_ window: NSWindow) {
        let size = window.frame.size
        let visible = panelScreen?.visibleFrame ?? .zero
        let inset = PanelLayout.screenInset
        var anchor = CGPoint(x: visible.maxX - size.width - inset,
                             y: visible.maxY - size.height - PanelLayout.anchorGap)
        if let button = statusItem.button, let host = button.window {
            let frame = host.convertToScreen(button.convert(button.bounds, to: nil))
            if visible.intersects(frame) {
                anchor.x = min(max(frame.maxX - size.width, visible.minX + inset),
                               visible.maxX - size.width - inset)
                anchor.y = frame.minY - size.height - PanelLayout.anchorGap
            }
        }
        window.setFrameOrigin(NSPoint(x: anchor.x, y: max(anchor.y, visible.minY + inset)))
    }

    private func makePanelWindow() -> PanelHostWindow {
        let host = NSHostingController(rootView: PanelView(store: panelStore))
        // The panel is the one window in this app whose height is genuinely content-driven: two
        // sessions and twenty servers are different windows. .preferredContentSize hands the size
        // to SwiftUI, and windowDidResize below re-pins the top edge so it grows downward.
        host.sizingOptions = [.preferredContentSize]

        // Built at the width the CONTENT will use, not at a constant beside it: the view frames
        // itself at boxWidth, and a window that started at a different number would sit at the
        // wrong anchor until the first resize moved it.
        let window = PanelHostWindow(
            contentRect: NSRect(x: 0, y: 0, width: panelStore.snapshot.width, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host
        window.isOpaque = false
        window.backgroundColor = .clear
        // The shadow is computed from the alpha channel, and the rounded material inside the
        // SwiftUI view is what supplies it — so the shadow follows the corners rather than
        // squaring them off. It has to be invalidated whenever the content resizes.
        window.hasShadow = true
        window.level = .popUpMenu       // 101, what NSPopupMenuWindow itself uses
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary,
                                     .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        window.onCancel = { [weak self] in
            self?.closePanel()
            self?.handPanelFocusBack()
        }
        window.delegate = self
        return window
    }

    // MARK: NSWindowDelegate

    /// Switching to another app closes the panel, the way a menu closes. Settings is not an
    /// exception to work around: opening it goes through closePanel() first.
    func windowDidResignKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panelWindow else { return }
        closePanel()
    }

    /// SwiftUI resizes the window from the bottom-left, so growing content would push the panel's
    /// top edge up into the menu bar. The top is the edge that must not move: it is pinned to the
    /// status item the panel hangs from.
    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panelWindow,
              window.isVisible else { return }
        positionPanel(window)
        window.invalidateShadow()
    }

    // MARK: dismissal

    /// Clicking anywhere else closes the panel, which is the one menu behaviour a window of our
    /// own does not inherit. A global monitor is enough on its own: it never fires for events
    /// delivered to our own windows, so clicks inside the panel are not mistaken for clicks past
    /// it. The status item's own click is a different case entirely and is handled in
    /// togglePanel() — it never reaches a monitor at all, because the status bar is ours too.
    private func startPanelWatch() {
        stopPanelWatch()
        panelClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.closePanel()
            }
        panelKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.panelKey(event) == true ? nil : event
        }
    }

    private func stopPanelWatch() {
        for monitor in [panelClickMonitor, panelKeyMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        panelClickMonitor = nil
        panelKeyMonitor = nil
    }

    /// True when the key was the Live list's and has been acted on.
    private func panelKey(_ event: NSEvent) -> Bool {
        guard let window = panelWindow, event.window === window else { return false }
        let field = window.firstResponder as? NSTextView
        // An input method in mid-composition uses the arrows and Return itself.
        guard field?.hasMarkedText() != true,
              let key = PanelKey.match(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                       sideways: field == nil && !(window.firstResponder is NSControl))
        else { return false }
        return panelStore.perform(key)
    }

    // MARK: the text dump

    /// What CONTROL_BAR_DUMP_MENU prints. Looking at the real thing is not a reliable check: a
    /// crowded menu bar parks the status item off-screen behind a manager's chevron, so the panel
    /// can be perfectly healthy and completely invisible. This reads the panel that would be drawn
    /// — and, near enough, what VoiceOver would say about it.
    func describePanel() -> String {
        // The banner is cached from the open path, and the dump never opens the panel — without
        // this the one thing someone runs the dump to check ("is it offering the update?") is the
        // one thing it could never print.
        panelStore.refreshUpdateBase()
        panelStore.refresh()
        let snapshot = panelStore.snapshot
        var lines: [String] = []
        if let update = snapshot.update {
            lines.append("[update] \(update.kind) \(update.version)"
                + (update.stage.map { " — \($0)" } ?? ""))
        }
        // The strip as LimitsStrip lays it out: its title line with the layout and the height the
        // panel reserves for it, each group with its header mark and height, its rows, the calm
        // rows, and which group sits behind the switcher. The model check pins this text, so the
        // dump is the headless way to see what the panel draws.
        if snapshot.visibility.limits {
            let strip = snapshot.limits.dump
            lines += strip.prefix(1)
            // The orange blocks the strip draws above itself: the dump is where a failed poll has
            // to be checked from, and it used to drop them.
            for notice in snapshot.limitsNotices {
                lines.append("  [notice] \(notice.title) — \(notice.hint)" + (notice.offerSignIn ? "  [sign in]" : ""))
            }
            lines += strip.dropFirst()
        }
        if snapshot.visibility.chance, let odds = snapshot.resetOdds { lines += describeResetOdds(odds) }
        if snapshot.visibility.sessions {
            lines.append("Sessions (\(snapshot.sessions.count))")
            if let hooks = snapshot.hooks {
                lines.append("  [hooks] \(hooks.title) — \(hooks.reason)"
                    + (hooks.hint.map { " — \($0)" } ?? "")
                    + (hooks.checking ? "  [checking]" : ""))
            }
            if snapshot.sessions.isEmpty, snapshot.hooks == nil, !snapshot.codexHooksBlocked {
                lines.append("  " + FirstRun.emptyHint(installed: snapshot.installedCopy)
                    + (snapshot.installedCopy ? "" : "  [Show in Finder]"))
            }
            for group in SessionActivityGroup.allCases {
                let rows = snapshot.sessions.filter { $0.activityGroup == group }
                guard !rows.isEmpty else { continue }
                lines.append("  \(group.rawValue) (\(rows.count))")
                for session in rows {
                    lines.append("    \(session.name) · \(session.subtitle)"
                        + (session.pct.map { "  ctx \(session.assumed ? "~" : "")\($0)%" } ?? "")
                        + (session.tag.isEmpty ? "" : "  " + session.tag)
                        + (session.threadURL.map { "  → \($0.absoluteString)" } ?? ""))
                }
            }
            if snapshot.hiddenIdle > 0 { lines.append("  \(snapshot.hiddenIdle) idle hidden") }
            if snapshot.offerOpenClaude { lines.append("  Open Claude") }
            if snapshot.codexHooksBlocked {
                lines.append("  Approve Codex's hooks to see its sessions"
                    + " (\(snapshot.codexHooksUntrusted) waiting)")
            }
        }
        if snapshot.visibility.mcp {
            lines.append("MCP — " + [snapshot.mcp.summary, snapshot.mcp.toolsLine]
                .filter { !$0.isEmpty }.joined(separator: " · "))
            if let change = snapshot.mcp.change { lines.append("  changed: \(change)") }
            for group in snapshot.mcp.groups {
                lines.append("  \(group.title)")
                for server in group.servers {
                    lines.append("    \(server.state) \(server.name)  \(server.tail)"
                        + (server.enabled ? "" : "  [off]")
                        + (server.tools.isEmpty ? "" : "  (\(server.tools.count) tools)"))
                }
            }
            if !snapshot.mcp.waitingAuth.isEmpty {
                lines.append("  Waiting for authorisation — run /mcp in a terminal")
                for name in snapshot.mcp.waitingAuth { lines.append("    \(name)") }
            }
            if let error = snapshot.mcp.error { lines.append("  Check failed: \(error)") }
        }
        lines.append("Usage…   ⌘U")
        lines.append("Settings…   ⌘,")
        lines.append("Quit   ⌘Q")
        return lines.joined(separator: "\n")
    }

    private func describeResetOdds(_ odds: PanelResetOdds) -> [String] {
        guard odds.state == "ok" else {
            return ["Reset chance · 24h — \(odds.state)" + (odds.note.isEmpty ? "" : ": \(odds.note)")]
        }
        let pct = { (value: Int?) in value.map { "\($0)%" } ?? "—" }
        var lines = ["Reset chance · 24h — \(odds.note)" + (odds.stale ? "  [stale]" : "")]
        for row in odds.rows {
            lines.append("  \(row.title)  24h \(pct(row.p24))  48h \(pct(row.p48))  7d \(pct(row.p7d))"
                + (row.lastReset.map { "  · last reset \($0)" } ?? ""))
            if let counts = row.counts { lines.append("    \(counts)") }
            if let banked = row.banked { lines.append("    \(banked)") }
        }
        return lines
    }
}
