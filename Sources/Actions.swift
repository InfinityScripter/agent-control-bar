import Cocoa

// What the panel's controls actually do: opening a session's window, the two System Settings
// panes this app deep-links into, and quitting.
//
// These were the menu's @objc handlers. The menu is gone (see PanelWindow.swift), the handlers are
// not: the rules in openSession below are the product of a long line of "the click did nothing"
// reports, and none of them had anything to do with how the row was drawn.
extension StatusController {
    func openCodexHistoryThread(_ thread: CodexHistory.Thread, completion: @escaping (Bool) -> Void) {
        guard case .loaded(let history, let canOpenInCodex) = codexHistory,
              history.threads.contains(thread), !hiddenModelServices.contains(thread.service)
        else { completion(false); return }
        reloadSessions()
        if let session = sessions[Provider.codex.id + ":" + thread.id] {
            let url = SessionFormat.codexThreadURL(session)
            let desktopAvailable = url != nil
                && NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.codexBundleID) != nil
            guard !hiddenModelServices.contains(session.modelService),
                  desktopAvailable || !session.termBundle.isEmpty || !session.termProgram.isEmpty
            else { completion(false); return }
            closePanel()
            openSession(session.key)
            completion(true)
            return
        }
        guard canOpenInCodex, let url = thread.threadURL,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.codexBundleID)
        else { completion(false); return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { [weak self] app, error in
            DispatchQueue.main.async {
                let opened = app != nil && error == nil
                if opened { self?.closePanel() }
                completion(opened)
            }
        }
    }

    func copyCodexResumeCommand(_ thread: CodexHistory.Thread) -> Bool {
        guard case .loaded(let history, _) = codexHistory, history.threads.contains(thread),
              !hiddenModelServices.contains(thread.service),
              let command = thread.resumeCommand(codexHome: history.codexHome)
        else { return false }
        reloadSessions()
        guard sessions[Provider.codex.id + ":" + thread.id] == nil else {
            refreshCounts()
            return false
        }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(command, forType: .string)
    }

    /// A chat still running opens like its Live row would. Otherwise only a desktop-app chat can
    /// be opened, through the same record lookup a desktop row uses; a chat the app has no record
    /// of reports failure instead of merely raising the app, which would look like it worked.
    func openClaudeHistoryThread(_ thread: ClaudeHistory.Thread) -> Bool {
        guard case .loaded(let history) = claudeHistory, history.threads.contains(thread) else { return false }
        reloadSessions()
        if let session = sessions[Provider.claude.id + ":" + thread.id] {
            guard !hiddenModelServices.contains(session.modelService), session.hasFocusTarget else { return false }
            closePanel()
            openSession(session.key)
            return true
        }
        guard thread.opensInDesktop, let local = DesktopSessions.sessionID(forCLI: thread.id),
              let url = DesktopSessions.focusURL(sessionID: local), NSWorkspace.shared.open(url)
        else { return false }
        closePanel()
        return true
    }

    func copyClaudeResumeCommand(_ thread: ClaudeHistory.Thread) -> Bool {
        guard case .loaded(let history) = claudeHistory, history.threads.contains(thread),
              let command = thread.resumeCommand
        else { return false }
        reloadSessions()
        guard sessions[Provider.claude.id + ":" + thread.id] == nil else {
            refreshCounts()
            return false
        }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(command, forType: .string)
    }

    func dismissSession(_ session: PanelSession) {
        // Refresh first so a click on an older panel snapshot cannot hide the latest event.
        reloadSessions()
        do {
            let removed = try board.dismiss(key: session.id, version: session.version) { [self] versions in
                try SessionDismissals.save(versions, at: dismissalPath)
            }
            sessionDismissalError = removed ? nil : "This session changed. Review its latest activity and try again."
        } catch {
            sessionDismissalError = "Could not save Remove from list. The session is still shown. Try again."
            NSLog("ClaudeControlBar: could not save session dismissal: \(error)")
        }
        evaluate()
        refreshCounts()
        panelStore.refresh()
    }


    // Files & Folders — the pane holding the per-app network-volumes switch. Same undocumented
    // scheme as the notifications pane below; the bare Privacy pane is the fallback.
    @objc func openFilesPrivacySettings() {
        for link in ["x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
                     "x-apple.systempreferences:com.apple.preference.security"] {
            if let url = URL(string: link), NSWorkspace.shared.open(url) { return }
        }
        NSLog("ClaudeControlBar: privacy settings pane did not open")
    }

    // Deep link into this app's own Notifications pane. URL(string:) only checks syntax; whether
    // the pane id still resolves is decided by System Settings at open() — the scheme is
    // undocumented and has shifted between macOS releases — so a failed open falls back to
    // Settings' root: a landing page and a Console trace instead of a click that does nothing.
    @objc func openNotificationSettings() {
        var link = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let id = Bundle.main.bundleIdentifier { link += "?id=" + id }
        if let url = URL(string: link), NSWorkspace.shared.open(url) { return }
        NSLog("ClaudeControlBar: notification settings pane did not open")
        if let root = URL(string: "x-apple.systempreferences:com.apple.systempreferences") {
            NSWorkspace.shared.open(root)
        }
    }



    @objc func quit() {
        // NSApp.terminate tears down our threads but NOT the spawned build — bash and its
        // compilers would be orphaned, finish minutes later and swap the bundle with nobody
        // left to restart into it. Ending the child turns that into an ordinary failed build.
        updateBuild?.terminate()
        updateDownload?.cancel()
        let marker = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/control-bar/quit-intent")
        FileManager.default.createFile(atPath: marker, contents: nil)
        NSApp.terminate(nil)
    }

    func openClaude(onFailure: (() -> Void)? = nil) {
        let ws = NSWorkspace.shared
        guard let url = ws.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else {
            onFailure?()
            return
        }
        ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { app, error in
            if app == nil || error != nil {
                DispatchQueue.main.async { onFailure?() }
            }
        }
    }

    /// Clearing the poll stamp is what brings the figures back without a restart: the next panel
    /// opening then polls at once instead of sitting out the 60-second gate in pollLimits.
    func signInClaude() {
        runQuietCommand(.claudeLogin)
        lastLimitsPoll = 0
    }

    // Row click. Desktop session: switch the app to THAT conversation (see DesktopSessions).
    // Merely focusing the app was the bug — it is normally frontmost already, so every row did
    // nothing visible and all of them did the same nothing. Focusing the app is still the
    // fallback for a conversation this machine has no record of.
    // CLI session: bring its terminal APP to the front (zero permission). Targeting the exact
    // window/tab needs a one-time Automation grant, deferred to the opt-in build (issue #19).
    //
    // Takes the row's key and reads the session here. Where a session runs is this controller's
    // knowledge, and the next host's extra field should not have to ride through the snapshot the
    // panel draws only to be handed straight back.
    func openSession(_ key: String, onFailure: (() -> Void)? = nil) {
        guard let s = sessions[key] else { onFailure?(); return }
        if s.isT3Run {
            guard let url = t3Snapshot.links[key] else { onFailure?(); return }
            // With no hook row to name the build, the app whose server reported the run is it. The
            // server is a helper process, so the app itself is somewhere above.
            var recorded = board.recordedBundle(of: s)
            if recorded.isEmpty, let server = t3Snapshot.servers[key] {
                recorded = RunningProcesses.nearest(server) { pid in
                    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                        .flatMap { Self.app($0, claims: url.scheme) ? $0 : nil }
                } ?? ""
            }
            if Self.app(recorded, claims: url.scheme) {
                openTool(["-b", recorded, url.absoluteString], onFailure: onFailure)
            } else if !NSWorkspace.shared.open(url) {
                onFailure?()
            }
            return
        }
        // T3 Code session: open ITS thread. The recorded bundle id names the app at best — and a
        // launcher wrapped around it at worst — so `open -b` below would raise a window that is
        // showing some other thread, or start the launcher. The link goes to the recorded app when
        // that app takes it, because two installed builds claim one scheme; otherwise
        // LaunchServices picks. With no handler installed, or no environment id on this machine,
        // the click falls through to the ordinary rules.
        //
        // Only a session T3 Code runs itself, which its entrypoint says. The thread id alone does
        // not: every descendant of a thread inherits the variable — an editor or a tmux server
        // first started from T3's terminal — and those sessions keep their own window.
        if s.entrypoint == "t3-code",
           let url = T3Sessions.threadURL(threadID: s.t3Thread, home: T3Sessions.home(ofThread: s.t3Thread)) {
            if Self.app(s.termBundle, claims: url.scheme) {
                openTool(["-b", s.termBundle, url.absoluteString], onFailure: onFailure)
                return
            }
            if NSWorkspace.shared.urlForApplication(toOpen: url) != nil, NSWorkspace.shared.open(url) { return }
        }
        // Codex's own deep link, when the model half decided this session is one to follow there
        // (SessionFormat.codexThreadURL says which). `open -b` pins the receiving app rather than
        // letting LaunchServices pick among whatever else claims `codex://` — the same precaution
        // the editor branch below takes, and for the same reason.
        //
        // Check for the app first so the terminal fallback still works without Codex installed.
        if let threadURL = SessionFormat.codexThreadURL(s), NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: Self.codexBundleID) != nil {
            openTool(["-b", Self.codexBundleID, threadURL.absoluteString], onFailure: onFailure)
            return
        }
        if s.provider == "cursor", s.surface == "ide" {
            openTool(["-b", s.termBundle.isEmpty ? Session.cursorEditorBundleID : s.termBundle], onFailure: onFailure)
            return
        }
        if s.entrypoint == "claude-desktop" {
            // The lookup reads the head of every record the desktop app keeps, hundreds on a
            // busy machine, so it stays off the main thread.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let url = DesktopSessions.sessionID(forCLI: s.id).flatMap(DesktopSessions.focusURL)
                DispatchQueue.main.async {
                    guard let url else { self?.openClaude(onFailure: onFailure); return }
                    if !NSWorkspace.shared.open(url) { onFailure?() }
                }
            }
            return
        }
        // Extension-panel session: jump to the CONVERSATION, not just the editor. The Claude
        // Code extension registers a URI handler (read out of its extension.js):
        // <scheme>://anthropic.claude-code/open?session=<id> resumes exactly this session in
        // the panel. The scheme comes from the editor's own Info.plist — Cursor says "cursor",
        // VS Code "vscode" — so no fork catalog; `open -b` pins the receiving app in case two
        // forks claim one scheme. An editor without the handler still comes to the front.
        if s.entrypoint == "claude-vscode", !s.termBundle.isEmpty, let scheme = urlScheme(ofBundle: s.termBundle) {
            openTool(["-b", s.termBundle, "\(scheme)://anthropic.claude-code/open?session=\(s.id)"],
                     onFailure: onFailure)
            return
        }
        // Everything past here is a session living in a terminal, and the two steps are "which
        // window and tab" then "failing that, which app". The exact step is tried first and only
        // when the user has asked for it: it sends an Apple Event, which costs a one-time macOS
        // Automation grant, and nobody should be made to answer that prompt for a click they
        // expected to be free.
        if exactTerminalFocus, !s.tty.isEmpty {
            switch focusTerminalTab(termProgram: s.termProgram, tty: s.tty) {
            case .focused:
                return
            case .denied:
                // The grant was refused. Switch the feature back off rather than leaving a toggle
                // on that silently does nothing, and clear the explanation's seen-flag so turning
                // it on again explains itself again. The reset is what makes that re-enable able
                // to work at all: macOS remembers a denial and never asks a second time.
                applyExactTerminalFocus(false)
                UserDefaults.standard.set(false, forKey: "exactFocusExplained")
                resetAutomationGrant()
            case .unsupported:
                break
            }
        }
        // The hooks record __CFBundleIdentifier, which names the exact hosting app — the
        // TERM_PROGRAM map below cannot: Cursor, Windsurf and VS Code all report "vscode"
        // (so the click opened the wrong editor), and the IDE extension panel sets no
        // TERM_PROGRAM at all (so the click did nothing). `open -b` takes the id verbatim.
        if !s.termBundle.isEmpty {
            openTool(["-b", s.termBundle], onFailure: onFailure)
            return
        }
        // Map TERM_PROGRAM to a name `open -a` understands; most terminals match verbatim.
        let app: String
        switch s.termProgram {
        case "Apple_Terminal": app = "Terminal"
        case "iTerm.app":      app = "iTerm"
        case "vscode":         app = "Visual Studio Code"
        case "WarpTerminal":   app = "Warp"
        case "":               onFailure?(); return  // unknown surface, nothing to focus
        default:               app = s.termProgram  // Ghostty, WezTerm, Tabby, Hyper, kitty, …
        }
        openTool(["-a", app], onFailure: onFailure)
    }

    /// The bundle id of Codex's desktop app, which is what registers the `codex://` scheme.
    static let codexBundleID = "com.openai.codex"

    /// What came of trying to focus one exact tab. Three outcomes and not a Bool, because the
    /// caller does something different with each: a refusal switches the feature off, a terminal
    /// that cannot be asked just falls through quietly, and only a refusal is the user's business.
    enum FocusOutcome { case focused, denied, unsupported }

    /// Focus the window and tab whose controlling terminal is `tty`, through AppleScript.
    ///
    /// Terminal and iTerm are the two that can be asked: both publish a tab's `tty` in their
    /// scripting dictionary, which is the only property that identifies a tab from the outside —
    /// a title can be rewritten by the shell and a window index moves the moment anything is
    /// dragged. Ghostty, WezTerm, kitty and Warp publish no such thing, so they are `.unsupported`
    /// and keep the old behaviour rather than getting a worse guess.
    ///
    /// The first call raises the macOS "…wants to control Terminal" prompt. It needs the
    /// apple-events entitlement to get that far at all — without it a hardened-runtime build has
    /// the event blocked before macOS can ask, which looks exactly like a click that did nothing
    /// (see build.sh, where the entitlement is signed in).
    func focusTerminalTab(termProgram: String, tty: String) -> FocusOutcome {
        // Normalised and vetted in the model half, where the check is pinned by a test: this
        // string is interpolated into an AppleScript literal, so what it may contain is a rule
        // about a session rather than a detail of this function.
        guard let dev = SessionFormat.ttyDevice(tty) else { return .unsupported }
        let script: String
        switch termProgram {
        case "Apple_Terminal":
            script = """
            tell application "Terminal"
              activate
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "\(dev)" then
                    set selected of t to true
                    set frontmost of w to true
                    return
                  end if
                end repeat
              end repeat
            end tell
            """
        case "iTerm.app":
            script = """
            tell application "iTerm"
              activate
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "\(dev)" then
                      select s
                      select t
                      tell w to select
                      return
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            """
        default:
            return .unsupported
        }
        var err: NSDictionary?
        // NSAppleScript runs on the main thread, and an Apple Event waits two minutes by default:
        // a terminal that has hung would take the menu bar with it. Until the grant is given, the
        // event also waits for the answer to the prompt, and that takes a person longer.
        let target = NSAppleEventDescriptor(
            bundleIdentifier: termProgram == "iTerm.app" ? "com.googlecode.iterm2" : "com.apple.Terminal")
        let granted = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false) == noErr
        NSAppleScript(source: "with timeout of \(granted ? 2 : 120) seconds\n\(script)\nend timeout")?
            .executeAndReturnError(&err)
        guard let err else { return .focused }
        // -1743 is errAEEventNotPermitted: the grant was refused, or was never given. Every other
        // error — the app is not running, the tab is gone, the dictionary changed — is a fallback,
        // because none of them is the user having said no to something.
        let code = (err["NSAppleScriptErrorNumber"] as? Int) ?? 0
        return code == -1743 ? .denied : .unsupported
    }

    /// Clear this app's Apple Events decisions so the next attempt can ask again.
    ///
    /// macOS records a refusal and never re-prompts, so without this, turning the feature back on
    /// after a refusal would produce a toggle that is on and a click that does nothing — the worst
    /// of the three possible states. `tccutil reset` edits the user's own TCC database and needs no
    /// privilege; it touches this app's entry and nothing else.
    func resetAutomationGrant() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "AppleEvents", id]
        try? p.run()
    }

    /// LaunchServices can refuse a request after /usr/bin/open starts. Check its exit
    /// status without blocking the menu bar while the destination opens.
    private func openTool(_ arguments: [String], onFailure: (() -> Void)?) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = arguments
        if let onFailure {
            p.terminationHandler = { process in
                guard process.terminationReason != .exit || process.terminationStatus != 0 else { return }
                DispatchQueue.main.async { onFailure() }
            }
        }
        do { try p.run() } catch { onFailure?() }
    }


    // Whether the app with this bundle id registers the scheme among its CFBundleURLTypes.
    static func app(_ bundleID: String, claims scheme: String?) -> Bool {
        guard let scheme, !bundleID.isEmpty else { return false }
        return urlTypes(ofBundle: bundleID).contains { $0.contains(scheme) }
    }

    // First CFBundleURLTypes scheme of the app carrying this bundle id; nil when the app is
    // gone or registers no URL scheme at all.
    func urlScheme(ofBundle bundleID: String) -> String? {
        Self.urlTypes(ofBundle: bundleID).compactMap(\.first).first
    }

    // The schemes of each of the app's CFBundleURLTypes, in order.
    private static func urlTypes(ofBundle bundleID: String) -> [[String]] {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let types = Bundle(url: appURL)?.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]]
        else { return [] }
        return types.compactMap { $0["CFBundleURLSchemes"] as? [String] }
    }
}
