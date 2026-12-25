import Cocoa

// The 0.4 s tick: re-read whatever the hooks and mcpbar.py rewrote, decide, and redraw. Every
// read is behind an mtime gate, so a quiet tick costs a few stat() calls and no parse.

extension StatusController {
    func loadLimits() {
        let path = (root as NSString).appendingPathComponent("limits.json")
        // A stat per tick, not a parse: this runs from tick() at 2.5 Hz for the app's whole
        // lifetime, and the file changes every few minutes at most. Writes are atomic renames,
        // so a changed mtime always means a whole new file. The oauth toggle nils limitsMTime
        // so its source-drop decision below re-runs without waiting for a rewrite.
        let stamp = FileStamp(path)?.modified
        if let stamp, stamp == limitsMTime { return }
        guard let data = FileManager.default.contents(atPath: path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        limitsMTime = stamp
        // Opting out has to mean the numbers go away, not just that they stop moving. The file
        // survives the switch (the statusLine capture writes the same one), so the source is
        // what decides: figures that came from the API are dropped the moment the API is off,
        // and the section says it has no data — which is what the README promises. Anything
        // captured from statusLine is the user's own second source and stays.
        if !oauthLimits, (root["source"] as? String) == "oauth" {
            limits = nil
            return
        }
        // The parse lives in Sources/Model/Limits.swift so the model check can cover it;
        // a file with no readable window at all reads as "no data", not as zeros.
        limits = Limits(json: root)
    }

    /// limits-status.json — why the last poll left limits.json as it was, when it did. Missing
    /// means an older backend that never writes it, and the panel then behaves as it always has.
    func loadLimitsStatus() {
        let path = (root as NSString).appendingPathComponent("limits-status.json")
        switch StateFileLook.at(path, gate: &limitsStatusMTime) {
        case .missing: limitsStatus = nil
        case .unchanged: break
        case .changed(let object): limitsStatus = LimitsStatus(json: object)
        }
    }

    /// The Codex and Antigravity files are read on the same stat-per-tick gate as the Claude one
    /// above; the gate and what its three answers mean are in Sources/Model/StateFileGate.swift.
    func codexStateFile(at name: String, gate: inout Date?) -> StateFileLook {
        StateFileLook.at((root as NSString).appendingPathComponent(name), gate: &gate)
    }

    /// codex/limits.json.
    ///
    /// Off has to mean the figures go away rather than stop moving, exactly as it does for the
    /// Anthropic poll: the file survives the switch, so the switch is what decides.
    func loadCodexLimits() {
        guard codexLimits else {
            codexWindows = nil
            return
        }
        switch codexStateFile(at: "codex/limits.json", gate: &codexLimitsMTime) {
        case .missing: codexWindows = nil
        case .unchanged: break
        case .changed(let object): codexWindows = LimitsSet(codex: object)
        }
    }

    func loadCodexLimitsStatus() {
        switch codexStateFile(at: "codex/limits-status.json", gate: &codexLimitsStatusMTime) {
        case .missing: codexLimitsStatus = nil
        case .unchanged: break
        case .changed(let object): codexLimitsStatus = LimitsStatus(json: object)
        }
    }

    /// antigravity/limits.json, on the same gate. Off drops the figures, as for Codex: the file
    /// outlives the switch. So does a missing agy: nothing will ask again, and the last figures
    /// would stay on screen as if current. The gate is cleared so the file is read again once agy
    /// is back, which no switch announces.
    func loadAntigravityLimits() {
        guard antigravityLimits, antigravityInstalled else {
            antigravityWindows = nil
            antigravityLimitsMTime = nil
            return
        }
        switch codexStateFile(at: "antigravity/limits.json", gate: &antigravityLimitsMTime) {
        case .missing: antigravityWindows = nil
        case .unchanged: break
        case .changed(let object): antigravityWindows = LimitsSet(antigravity: object)
        }
    }

    func loadAntigravityLimitsStatus() {
        switch codexStateFile(at: "antigravity/limits-status.json", gate: &antigravityLimitsStatusMTime) {
        case .missing: antigravityLimitsStatus = nil
        case .unchanged: break
        case .changed(let object): antigravityLimitsStatus = LimitsStatus(json: object)
        }
    }

    /// grok/ or opencode/ limits.json and limits-status.json, on the same gate. Off or missing
    /// drops the figures and clears the gate, as for Antigravity. So does a status that hides the
    /// provider: the writer removes the figures on an empty answer, and an old file read before
    /// that removal must not draw a plan the account no longer has.
    func loadSlowLimits(_ provider: String) {
        var state = slowLimits[provider] ?? SlowLimitsState()
        defer { slowLimits[provider] = state }
        switch codexStateFile(at: provider + "/limits-status.json", gate: &state.statusMTime) {
        case .missing: state.status = nil
        case .unchanged: break
        case .changed(let object): state.status = LimitsStatus(json: object)
        }
        guard slowLimitsOn(provider), !LimitsStatus.hides(state.status, provider: provider) else {
            state.windows = nil
            state.windowsMTime = nil
            return
        }
        switch codexStateFile(at: provider + "/limits.json", gate: &state.windowsMTime) {
        case .missing: state.windows = nil
        case .unchanged: break
        case .changed(let object):
            state.windows = provider == Provider.grok.id ? LimitsSet(grok: object) : LimitsSet(opencode: object)
        }
    }

    /// codex/hooks.json — how many of our hooks Codex is skipping for want of trust.
    ///
    /// No file means no answer rather than "all approved": the count is only ever written after
    /// Codex itself has been asked, and a machine where the command has not run yet must not be
    /// told its hooks are fine.
    func loadCodexHooks() {
        switch codexStateFile(at: "codex/hooks.json", gate: &codexHooksMTime) {
        case .missing: codexHooksUntrusted = 0; codexHooksListed = nil; codexHooksAnswered = false
        case .unchanged: break
        case .changed(let object):
            codexHooksUntrusted = (object["untrusted"] as? NSNumber)?.intValue ?? 0
            codexHooksListed = CodexHookTrust.listed(in: object)
            codexHooksAnswered = true
            codexApproveFailed = false
        }
    }

    func loadCodexAttention() {
        let path = (root as NSString).appendingPathComponent("codex/attention.json")
        engine.codexAttention = CodexAttention.read(at: path, gate: &codexAttentionMTime,
                                                   previous: engine.codexAttention)
    }

    /// The files the Usage window reads: the usage summary and its scan status, both account
    /// sidecars, both reset results, the saved prices. Each behind its own mtime gate, in
    /// UsageFiles (UsageData.swift), where the render mode reads fixtures through the same code.
    func loadUsageFiles() {
        usage.files.reload(root: root)
    }

    // MARK: state polling

    func tick() {
        // Whether to quit is not a four-times-a-second question — the decision behind it is
        // debounced by IdleQuit.delay anyway, so checking at this rate only bought the app a
        // steady CPU cost for an answer that cannot change meaningfully between looks.
        let now = Date().timeIntervalSince1970
        pollT3(now: now)
        reloadSessions()
        if now - lastLifecycleCheck >= 2 {
            lastLifecycleCheck = now
            checkLifecycle()   // after the reload: sessionCount() reads the listing it just made
        }
        // Both are mtime checks against a file another process rewrites atomically, so this is
        // a stat() per tick, not a parse — the parse happens only when something actually moved.
        if mcp.reloadIfChanged() { notifyMCPChange() }
        // Codex's file is re-read on the same tick and behind the same mtime gate, but without
        // the change notification: "a server went down" is worth interrupting someone about for
        // the agent they are working in, and a second notification for the other agent's servers
        // — refreshed on our own timer, not by anything they just did — is noise.
        if codexServers { codexMCP.reloadIfChanged() }
        loadLimits()
        loadLimitsStatus()
        notifyLimitsSignedOut()
        pollLimitsIfRolledOver(now: now)
        loadCodexLimits()
        loadCodexLimitsStatus()
        loadAntigravityLimits()
        loadAntigravityLimitsStatus()
        for provider in Provider.limitsOnly.map(\.id) { loadSlowLimits(provider) }
        // The panel's rows need the plan the account sidecars carry (Codex Free and Go name a
        // slot without a length by it), also before the Usage window has ever opened.
        usage.files.reloadAccounts(root: root)
        notifyPace(now: now)   // after every provider's limits are loaded
        notifyLimitBack(now: now)
        loadCodexHooks()
        loadAsks()
        loadCodexAttention()
        pollCodexAttention(now: now)
        // Only while its window is visible: seven stats a tick for a window most runs never open
        // would be work for nobody.
        if usageWindowVisible { tickUsageWindow(wall: now) }
        evaluate()
        // The panel is a live window, not a menu frozen at open time: the per-session clocks, the
        // limit figures and the server states all move under it. The store publishes only when
        // something actually differs, so a quiet tick costs one comparison and no redraw.
        refreshCounts()
    }

    /// The panel's limits: every agent's figures minus whichever the agent setting leaves out.
    var limitsBoard: LimitsBoard {
        agentDisplay.limits(claude: limits?.set, codex: codexWindows, antigravity: antigravityWindows,
                            cursor: cursorLimits, grok: slowLimits[Provider.grok.id]?.windows,
                            opencode: slowLimits[Provider.opencode.id]?.windows, forBar: false)
    }

    /// Cursor's plan usage as a group of the strip, from the figures the service-usage request
    /// already brought: no request of its own. Nil until they have arrived, while the service's
    /// block under the strip says why.
    var cursorLimits: LimitsSet? {
        guard case .ready(let usage, let measuredAt) = serviceUsage[.cursor].status else { return nil }
        return LimitsSet(cursor: usage, measuredAt: measuredAt.timeIntervalSince1970)
    }

    // Refresh `sessions` from the state directories; SessionBoard re-parses only the files whose
    // mtime changed.
    func reloadSessions() {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let list = { (dir: String) in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] }
        otherAgents.refresh(now: Date().timeIntervalSince1970, home: home, list: list)
        let listed = Provider.stateFiles(home: home, others: otherAgents.ids, list: list)
        let files = listed.compactMap { f -> SessionBoard.File? in
            guard let m = FileStamp(f.path)?.modified else { return nil }
            return SessionBoard.File(key: f.key, path: f.path, provider: f.provider, id: f.id, mtime: m)
        }
        board.reload(Provider.newest(files), read: { path in
            fm.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }, branch: freshBranch)
        board.reloadExternal(t3Sessions, nativeIDs: t3NativeIDs)
    }

    // The branch for a cwd a hook event just touched; see GitBranches.fresh.
    func freshBranch(_ cwd: String) -> String { git.fresh(cwd) }

    func playNeedsYou() {
        guard !needsYouSound.isEmpty else { return }
        if needsYouPlayer?.name != needsYouSound {
            needsYouPlayer = NSSound(named: NSSound.Name(needsYouSound))
            needsYouPlayer?.volume = NeedsYouSound.volume
        }
        needsYouPlayer?.stop()   // a second cue restarts the clip instead of being dropped
        needsYouPlayer?.play()
    }

    func refreshSessionOwners(now: Double) {
        guard !sessionOwnerProbeRunning, now - lastSessionOwnerProbe >= 2,
              sessions.values.contains(where: { $0.provider == "codex" && $0.surface == "cli" && !$0.tty.isEmpty })
        else { return }
        lastSessionOwnerProbe = now
        sessionOwnerProbeRunning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = RunningProcesses.codexSnapshot()
            DispatchQueue.main.async {
                self?.sessionOwners = snapshot
                self?.sessionOwnerProbeRunning = false
            }
        }
    }

    func evaluate() {
        let now = Date().timeIntervalSince1970
        refreshSessionOwners(now: now)
        let agents = agentDisplay
        let rules = SessionBoard.Rules(soundThreshold: soundThreshold, stalePruneAge: stalePruneAge,
                                       thinkingWords: thinkingWords, needsYou: !needsYouSound.isEmpty || needsYouBanner,
                                       leads: agents.iconOnly ? [] : nil,
                                       hiddenModelServices: agents.hiddenServices)
        let tick = board.tick(now: now, rules: rules, pidAlive: pidAlive,
                              frontmost: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
                              frontmostHosts: { session in
            NSWorkspace.shared.frontmostApplication.map {
                RunningProcesses.descends(session.pid, from: $0.processIdentifier)
            } ?? false
        }, owner: { [self] session in
            if session.ownedByCursorEditor {
                // Cache only a live result. A new session may arrive just after the editor relaunches.
                if now - cursorEditorSeenAt < 2 { return .alive }
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: Session.cursorEditorBundleID)
                guard running.contains(where: { !$0.isTerminated }) else { return .dead }
                cursorEditorSeenAt = now
                return .alive
            }
            guard let snapshot = sessionOwners, now - snapshot.takenAt.timeIntervalSince1970 < 5
            else { return .unknown }
            return snapshot.presence(of: session)
        }, persistReaped: { [self] versions in
            try SessionDismissals.save(versions, at: dismissalPath)
        })
        if let error = tick.reapError {
            sessionDismissalError = "Could not save closed sessions. They are still shown; cleanup will retry."
            NSLog("ClaudeControlBar: could not save session cleanup: \(error)")
        } else if !tick.reaped.isEmpty {
            sessionDismissalError = nil
        }
        // Closed versions are persisted before being hidden, so PID reuse after a restart
        // cannot restore them. A hook written during persistence has a different version.
        // Kept only for directories a live session still points at.
        git.keep(only: Set(sessions.values.map(\.cwd)))
        if tick.chime { completionSound?.play() }
        if tick.needsYou { playNeedsYou() }   // one cue per tick however many sessions asked at once
        updateNeedsYouBanners(asking: tick.asking)

        renderMenuBar(now: now)
    }
}

/// One slow source's figures, the last check's outcome, the gates they are read through and the
/// check's pace: Grok's and OpenCode Go's, kept by provider id in StatusController.slowLimits.
struct SlowLimitsState {
    var windows: LimitsSet?
    var windowsMTime: Date?
    var status: LimitsStatus?
    var statusMTime: Date?
    var poll = SlowLimitsPoll()
    var timer: Timer?
}
