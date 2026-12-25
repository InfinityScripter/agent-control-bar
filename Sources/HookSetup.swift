import Cocoa

// Installing the session hooks and keeping an eye on them — at launch, on a retry timer, and from
// the buttons in the panel and Settings. The verdicts and the node search are in
// Sources/Model/HookInstall.swift; this file runs them and keeps the state they report.

extension StatusController {
    // MARK: hooks

    /// Installs the hooks, then makes sure the node they call starts. At launch, again on a timer
    /// while that keeps failing, when the panel opens on an empty Sessions tab, and whenever
    /// someone presses the button in the panel or in Settings.
    ///
    /// The installer runs on every launch, not once per version. It is idempotent — it compares
    /// and writes nothing when nothing differs — and it is also what reclaims the hooks when the
    /// plugin channel goes away, which is not a version change at all. A version gate got this
    /// exactly backwards: remove the hooks by hand (or have another install remove them) and the
    /// app would never put them back, because UserDefaults still said "done".
    ///
    /// And a failure is a state, not a log line. This used to spawn the installer with `try?`,
    /// never read how it ended, and leave the next attempt to the next launch. A node that died in
    /// dyld therefore looked like a finished install, and the Sessions tab said "No session
    /// running" for as long as the app stayed up — hours — with sessions plainly running.
    ///
    /// `thenApproveCodex` is the Settings button and nothing else: a launch or a retry never
    /// approves anything in Codex. It waits for the installer, so what gets approved is the
    /// hooks.json this install left behind rather than the one it was about to replace.
    func checkHooks(thenApproveCodex: Bool = false) {
        // A build run out of build/ keeps its hands off settings.json, as before; it simply has no
        // verdict to show, and Settings says why.
        guard isInstalledCopy, !hookCheckRunning else { return }
        guard let installer = Bundle.main.path(forResource: "install", ofType: "js") else {
            // No retry timer: a file missing from the bundle does not come back by itself.
            hookHealth = .notInstalled(reason: "This copy of the app has no install.js inside it.",
                                       hint: "Reinstall the app.")
            hookCheckedAt = Date().timeIntervalSince1970
            refreshCounts()
            return
        }
        hookCheckRunning = true
        hookRetryTimer?.invalidate()
        hookRetryTimer = nil
        refreshCounts()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (health, trace) = Self.installHooks(installer: installer)
            DispatchQueue.main.async {
                guard let self else { return }
                // Logged when something is wrong and when the verdict moves — a launch that finds
                // everything in place, or an empty-tab look that changes nothing, stays quiet.
                if health.problem != nil || health != self.hookHealth {
                    NSLog("ClaudeControlBar: hooks — \(trace)")
                }
                self.hookCheckRunning = false
                self.hookCheckedAt = Date().timeIntervalSince1970
                // The tools have just arrived: ask now for what Python could not answer.
                if self.hookHealth == .noPython, health.problem == nil {
                    self.refreshMCP()
                    self.pollLimits()
                }
                self.hookHealth = health
                if health.problem != nil {
                    self.hookFailures += 1
                    self.scheduleHookRetry()
                } else {
                    self.hookFailures = 0
                }
                self.refreshCounts()
                if thenApproveCodex, self.codexInstalled {
                    self.approveCodexHooks()
                }
            }
        }
    }

    /// Re-point the statusLine wrapper after a rename or a plugin update moved it. Installed copies
    /// only, like checkHooks: a build run out of build/ would otherwise write its own throwaway
    /// path into the user's settings.json, and the next installed launch would have to undo it.
    /// The script decides whether the command is ours and dead; nothing here reads its answer.
    func healStatusLine() {
        guard isInstalledCopy else { return }
        runQuietCommand(.statuslineHeal)
    }

    /// Looks again after a failure, sooner at first and then every few minutes — so a node
    /// repaired by `brew upgrade` is noticed without a restart, which is the step that never
    /// happened when "next launch" was the only retry.
    func scheduleHookRetry() {
        hookRetryTimer?.invalidate()
        let timer = Timer(timeInterval: HookInstall.retryDelay(afterFailures: hookFailures),
                          repeats: false) { [weak self] _ in self?.checkHooks() }
        // .common, so it fires while the panel is open — which is when someone is watching for it.
        RunLoop.main.add(timer, forMode: .common)
        hookRetryTimer = timer
    }

    /// One look, off the main thread: find a node that starts, run the installer with it, and
    /// check the node the hook commands will call. Returns the verdict and a line for the log.
    static func installHooks(installer: String) -> (HookHealth, String) {
        let (node, rejected) = hookNode()
        let dead = rejected.map { "\($0.path) does not start (\(HookInstall.describe($0.run)))" }
        guard let node else {
            let health = HookInstall.health(rejected: rejected, installer: nil, runtime: nil,
                                            python: HookInstall.python3Present())
            return (health, (["no working node"] + dead).joined(separator: "; "))
        }
        let run = HookInstall.run(node, [installer], timeout: 60)
        let health = HookInstall.health(rejected: rejected, installer: run,
                                        runtime: HookInstall.hookRuntime(),
                                        python: HookInstall.python3Present())
        let said = run.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let trace = dead + ["install.js via \(node): \(run.end)" + (said.isEmpty ? "" : " — " + said)]
        return (health, trace.joined(separator: "; "))
    }

    private static func hookNode() -> (String?, [HookInstall.Rejected]) {
        var (node, rejected) = HookInstall.firstRunning(nodeCandidates())
        if node == nil, let found = shellNode(), !rejected.contains(where: { $0.path == found }) {
            let second = HookInstall.firstRunning([found])
            node = second.node
            rejected += second.rejected
        }
        return (node, rejected)
    }

    /// Settings › About & Updates › Uninstall…: the bundled uninstall.js, then this copy of the app
    /// into the Trash. Only after the confirmation, and only if the script undid everything — a
    /// trashed app whose hooks or status line are still in place leaves them pointing nowhere.
    func confirmUninstall() {
        guard isInstalledCopy, !hookCheckRunning, !cursorHooksBusy, !antigravityHooksBusy else { return }
        let alert = NSAlert()
        alert.messageText = "Uninstall Agent Control Bar?"
        alert.informativeText = Self.uninstallExplanation
        // Cancel first, so Return does not uninstall.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Uninstall").hasDestructiveAction = true
        // Held from before the question until the app quits, so that no retry installs the hooks
        // back meanwhile: its timer fires under a modal alert too.
        hookCheckRunning = true
        hookRetryTimer?.invalidate()
        hookRetryTimer = nil
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else {
            hookCheckRunning = false
            if hookHealth.problem != nil { scheduleHookRetry() }
            return
        }
        refreshCounts()
        settingsStore.refresh()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Asked first: the script cannot be undone once it has run.
            let problem = FileManager.default.isDeletableFile(atPath: Bundle.main.bundlePath) ? Self.runUninstaller()
                : "This user may not delete the app. Nothing was changed."
            DispatchQueue.main.async {
                guard let self else { return }
                if let problem { return self.uninstallFailed(problem) }
                do {
                    try FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil)
                } catch {
                    return self.uninstallFailed("The hooks are removed, but the app could not be moved "
                        + "to the Trash: \(error.localizedDescription)")
                }
                // The menu's Quit: a session still open must not start the app again, and an update
                // being built must not put it back.
                self.quit()
            }
        }
    }

    private static let uninstallExplanation: String =
        "This removes the app’s hooks, restores your status line and moves the app to the Trash. "
        + "Your own hooks stay. Saved keys stay in Keychain, and the data folder ~/.claude/control-bar stays.\n\n"
        + "If you added the Claude Code plugin, also run /plugin uninstall claude-control-bar there, "
        + "or it will install the app again."

    /// nil when everything was undone, otherwise the reason in the script's own words.
    private static func runUninstaller() -> String? {
        guard let node = hookNode().0,
              let script = Bundle.main.path(forResource: "uninstall", ofType: "js")
        else { return "The bundled uninstaller or Node.js could not be found." }
        let run = HookInstall.run(node, [script, "--keep-app"], timeout: 60, errorsOnly: true,
                                  environment: BackendCommand.environment)
        return run.succeeded ? nil : HookInstall.describe(run)
    }

    /// The app stays, so Claude Code's and Codex's hooks go back in. The rest was the user's choice
    /// in Settings, and is theirs to make again.
    private func uninstallFailed(_ reason: String) {
        hookCheckRunning = false
        checkHooks()
        updateCursorHooks(enabled: nil)
        updateAntigravityHooks(enabled: nil)
        NSLog("ClaudeControlBar: uninstall — \(reason)")
        let alert = NSAlert()
        alert.messageText = "Couldn’t uninstall"
        alert.informativeText = reason + "\n\nThe app stays installed, with its Claude Code and Codex hooks. Check the Cursor and Antigravity switches in Settings, the answers in the panel, and the status line’s limits capture: they may be off now."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// nil checks the actual configuration when Settings opens.
    func updateCursorHooks(enabled: Bool?) {
        guard isInstalledCopy, !cursorHooksBusy else { return }
        // Only the user's click turning the hooks on, not the status check: a newer decision than
        // an old hide of Cursor, while merely finding hooks installed decides nothing.
        if enabled == true { subscriptionSelection.clearHide(.cursor, defaults: .standard) }
        cursorHooksBusy = true
        cursorHookError = nil
        settingsStore.refresh()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (installed, problem) = Self.agentHooks("cursor", enabled: enabled,
                                                       file: "~/.cursor/hooks.json", agent: "Cursor")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cursorHooksEnabled = installed
                self.cursorHookError = problem
                self.cursorHooksBusy = false
                self.settingsStore.refresh()
            }
        }
    }

    /// The same for the agy hooks in ~/.gemini/config/hooks.json; nil checks when Settings opens.
    func updateAntigravityHooks(enabled: Bool?) {
        guard isInstalledCopy, !antigravityHooksBusy else { return }
        // As with Cursor: only a click turning the hooks on undoes an old hide of Antigravity.
        if enabled == true { subscriptionSelection.clearHide(.antigravity, defaults: .standard) }
        antigravityHooksBusy = true
        antigravityHookError = nil
        settingsStore.refresh()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (installed, problem) = Self.agentHooks("antigravity", enabled: enabled,
                                                       file: "~/.gemini/config/hooks.json", agent: "Antigravity")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.antigravityHooksEnabled = installed
                self.antigravityHookError = problem
                self.antigravityHooksBusy = false
                self.settingsStore.refresh()
            }
        }
    }

    /// Off the main thread: install or remove one agent's hooks with `--<flag>`, then ask
    /// `--<flag>-status` whether they are in place. The status contract is install.js's: 0 is
    /// installed, 1 with no output is not, anything else is an answer this app cannot read.
    private static func agentHooks(_ flag: String, enabled: Bool?, file: String,
                                   agent: String) -> (installed: Bool?, problem: String?) {
        guard let node = hookNode().0,
              let install = Bundle.main.path(forResource: "install", ofType: "js"),
              let uninstall = Bundle.main.path(forResource: "uninstall", ofType: "js")
        else { return (nil, "The bundled hook installer or Node.js could not be found.") }
        var problem: String?
        if let enabled {
            let change = HookInstall.run(node, [enabled ? install : uninstall, "--" + flag], timeout: 20)
            if !change.succeeded { problem = HookInstall.switchProblem(change, file: file) }
        }
        let check = HookInstall.run(node, [install, "--\(flag)-status"], timeout: 10)
        switch check.end {
        case .exited(0): return (true, problem)
        case .exited(1) where check.output.isEmpty: return (false, problem)
        default: return (nil, problem ?? "Couldn't read the \(agent) hook configuration.")
        }
    }

    /// Where a node may be, in the order they are tried — see HookInstall.nodeCandidates.
    static func nodeCandidates() -> [String] {
        let home = NSHomeDirectory()
        let versions = (try? FileManager.default.contentsOfDirectory(
            atPath: "\(home)/.nvm/versions/node")) ?? []
        return HookInstall.nodeCandidates(home: home, nvmVersions: versions)
    }

    /// The last resort, asked of the user's own shell. `/bin/zsh -lc node` saw only the login PATH,
    /// missing nvm/fnm set in .zshrc — hence the interactive spelling first.
    static func shellNode() -> String? {
        for args in [["-ilc", "command -v node"], ["-lc", "command -v node"]] {
            let result = HookInstall.run("/bin/zsh", args, timeout: 10)
            if let path = HookInstall.shellAnswer(result.output) { return path }
        }
        return nil
    }

    /// Approve this app's own hooks in Codex, then ask Codex again — because the person reading the
    /// panel or Settings has just pressed the button that says so.
    ///
    /// Only ever from a click. Codex asks for approval because hooks run outside its sandbox, and
    /// a launch that approved by itself would be this app deciding that on the user's behalf; the
    /// click is the user deciding it. Codex records the approval itself, with the hash it computed
    /// (see approve_codex_hooks in mcpbar.py), so what is approved is exactly what its own review
    /// screen would have shown. With nothing waiting it writes nothing and only asks again, which
    /// is also how someone who approved inside Codex checks that it took.
    ///
    /// Deliberately past askCodexAboutHooks's mtime gate. That gate exists so a handful of clicks
    /// in the MCP tab cannot spawn a `codex app-server` each, and it answers "nothing changed" for
    /// a Codex that has not written its config back yet. A button that answered "nothing to do"
    /// would read as the click having done nothing.
    func approveCodexHooks() {
        guard !codexHooksChecking else { return }
        codexHooksChecking = true
        codexApproveFailed = false
        refreshCounts()
        runQuietCommand(.codexHooksApprove) { [weak self] succeeded in
            guard let self else { return }
            // The next tick re-reads codex/hooks.json through its own mtime gate; clearing the
            // flag here is what turns the button back from "Approving…" to its own name.
            self.codexHooksChecking = false
            // Said beside the button: a Codex that was busy or refused used to turn "Approving…"
            // back into "Approve" without a word. The cause is in the log, via spawnBackend.
            self.codexApproveFailed = !succeeded
            self.codexTrustInputs = ""   // the gate has been overtaken, so let it re-measure
            self.refreshCounts()
        }
    }

    /// Open ~/.codex/hooks.json in the Finder, selected: the exact file Codex is asking the user to
    /// approve, to read before pressing Approve rather than after.
    @objc func revealCodexHooks() {
        let path = (codexHome as NSString).appendingPathComponent("hooks.json")
        guard FileManager.default.fileExists(atPath: path) else {
            NSWorkspace.shared.open(URL(fileURLWithPath: codexHome))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
