import Cocoa

// Turning the app's live state into the plain values the panel draws.
//
// Every rule here was in the menu builder before it was here, and the comments that explain the
// non-obvious ones came with them: which sessions are allowed to show, why a skipped limit window
// is skipped rather than zeroed, what a server's right-hand column says when it did not answer.
// The rules are the product of a lot of reported bugs; the presentation is what changed.
// Two of them have since moved to the model half, where the model check holds them: which sessions
// show (SessionRows) and the server column (MCPServer.tail).
extension StatusController {

    // MARK: sessions

    /// The sessions a user should see, in the order they should see them, and how many idle ones
    /// are folded away. `showIdle` lists those too.
    func panelSessions(now: Double, showIdle: Bool = false) -> (rows: [PanelSession], hiddenIdle: Int) {
        // Which sessions, and in what order, is decided in the model — see SessionRows. It reads
        // the effective state off the session, so one read since the last tick gets its state here.
        let known = sessions.mapValues { session -> Session in
            var s = session
            s.eff = engine.displayState(s, now: now)
            return s
        }
        let prune = showIdle ? 0 : stalePruneAge
        let rows = SessionRows.visible(Array(known.values), now: now, agents: agentDisplay,
                                       stalePruneAge: prune)
            .compactMap { known[$0] }
            .map { panelSession($0, now: now) }
        return (rows, SessionRows.hiddenIdle(Array(known.values), now: now, agents: agentDisplay,
                                             stalePruneAge: prune))
    }

    private func panelSession(_ s: Session, now: Double) -> PanelSession {
        let eff = s.eff
        let working = isWorkingState(eff) && s.startedAt > 0
        return PanelSession(
            id: s.key,
            sessionID: s.id,
            version: s.version,
            provider: s.provider,
            name: s.name,
            branch: s.branch,
            project: s.title.isEmpty ? "" : s.projectName,
            status: SessionFormat.rowStatus(s, now: now, working: workingStatus(s)),
            eff: eff,
            asyncQuestion: s.asyncQuestion,
            startedAt: working ? s.startedAt : nil,
            pct: s.pct,
            assumed: s.assumed,
            tag: SessionFormat.surfaceTag(s),
            canOpen: SessionFormat.canOpen(s),
            // Decided here, in the model half, rather than at the click: which of the two places a
            // Codex session can be read is the right one is a rule about the session, and rules
            // about sessions are what the model checks cover.
            threadURL: SessionFormat.codexThreadURL(s),
            resumeCommand: SessionFormat.resumeCommand(s),
            detail: PanelSessionDetail(
                model: s.model, dirty: s.dirty, tokens: s.tokens, window: s.window,
                cost: s.cost, duration: s.duration,
                linesAdded: s.linesAdded, linesRemoved: s.linesRemoved, cwd: s.cwd),
            modelService: s.modelService,
            ask: PermissionAsk.shown(in: asks, provider: s.provider, session: s.id, state: eff))
    }

    /// Unlike the menu bar label, a row always says something: with thinking words switched off the
    /// bar shows no text because the icon and the timer already carry the state, but a row reading
    /// "main ·  · 14s" reads as broken.
    private func workingStatus(_ s: Session) -> String {
        let word = workingLabel(s).trimmingCharacters(in: CharacterSet(charactersIn: "… "))
        return word.isEmpty ? (s.eff == "tool" ? "Working" : "Thinking") : word
    }

    // MARK: hooks

    /// The warning for the Sessions tab, or nil while the hooks are fine or not yet looked at.
    /// Nothing is said during the first look after launch: it takes a fraction of a second, and a
    /// "checking" line that flashes on every launch would teach the reader to ignore the block.
    func panelHooks() -> PanelHooks? {
        // Only an explicit hide silences it: the installer serves every hooked agent, and a Mac
        // where nothing is found yet is exactly where a missing Node has to be said. A missing
        // Python stops every agent's figures, so that one is said with Claude hidden too.
        guard !subscriptionSelection.hidden.contains(.anthropic) || hookHealth == .noPython,
              let problem = hookHealth.problem else { return nil }
        return PanelHooks(title: problem.title, reason: problem.reason, hint: problem.hint,
                          checking: hookCheckRunning)
    }

    // MARK: limits

    /// The connected services drawn as blocks under the strip. Cursor's figures, once they have
    /// arrived, are a group of the strip instead (cursorLimits), so its block is left for the
    /// states that have no figures: waiting for the first check, or a failed one.
    var panelAccountUsage: [ModelService: ServiceUsageBoard.Status] {
        let hidden = hiddenModelServices
        let cursorIsGroup = cursorLimits != nil
        return Dictionary(uniqueKeysWithValues: ServiceUsageBoard.services.compactMap { service in
            let status = serviceUsage[service].status
            guard !hidden.contains(service), status.hasKey, !(service == .cursor && cursorIsGroup) else { return nil }
            return (service, status)
        })
    }

    /// The limits strip: each provider's rows, the calm one-line states, and — when no provider
    /// has figures at all — the one line saying why. Which providers appear, with which rows, and
    /// how the strip is laid out and measured is decided in the model (LimitsBoard.rows,
    /// LimitsStrip); what is left here is gathering what it is built from.
    ///
    /// A provider with nothing to show is absent rather than present and empty. An empty bar reads
    /// as "you have not used this", which is not what "not installed", "not signed in" or "last
    /// measured a week ago" mean.
    func panelLimitsStrip(now: Double) -> LimitsStrip {
        let odds = resetOddsOn ? resetOdds : nil
        let earlyReset = Dictionary(uniqueKeysWithValues: Provider.sessionProviders.compactMap { agent in
            odds?.product(agent.id)?.p24.map { (agent.id, "Early reset chance in 24h: \($0)% (whenreset.app)") }
        })
        // The account sidecars are re-read on every tick (StatePolling), so the plans and the
        // extra rows they carry are as fresh as the figures beside them.
        return LimitsStrip(LimitsStripInputs(now: now, board: limitsBoard, accounts: usage.files.accounts,
                                             switcher: limitsLayout == .switcher, pick: limitsProvider,
                                             calm: panelCalmRows(now: now), emptyNote: panelLimitsEmptyNote(now: now),
                                             earlyReset: earlyReset, maxHeight: panelStripRoom(now: now)))
    }

    /// The most the strip may take before it goes behind the switcher: the screen less the
    /// panel's chrome, the list's minimum and everything else above the list.
    private func panelStripRoom(now: Double) -> CGFloat {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        return (screen?.visibleFrame.height ?? 600) - Self.panelChromeHeight - PanelTheme.minContentHeight
            - panelStripExtra(strip: LimitsStrip(), now: now)
    }

    /// Why the strip has no figures; drawn only while no provider has any.
    private func panelLimitsEmptyNote(now: Double) -> String {
        // Empty means the poll has not succeeded yet: switched off in Settings, or Claude Code is
        // not signed in through the browser OAuth flow (a `setup-token` login lacks the profile
        // scope the endpoint wants). Saying so beats an empty strip, and beats inventing a number.
        guard agentDisplay.inPanel(Provider.claude.id) else {
            if agentDisplay.inPanel(Provider.codex.id) {
                return codexLimits ? "No Codex limit data yet" : "Codex limits are switched off in Settings"
            }
            if agentDisplay.inPanel(Provider.antigravity.id) {
                // The block or the calm row already says why ("not available in your region"); a
                // second line under it saying there is no data would only repeat it.
                if limitsNotice(now: now, provider: Provider.antigravity.id) != nil { return "" }
                return AntigravityLimits.emptyStripText(enabled: antigravityLimits, installed: antigravityInstalled)
            }
            // The same for the limits-only agents, which are in the panel only with their switch
            // on and their app found. An empty one says nothing: it is hidden, not missing data.
            for provider in Provider.limitsOnly.map(\.id) where agentDisplay.inPanel(provider) {
                if limitsNotice(now: now, provider: provider) != nil
                    || LimitsStatus.hides(slowLimits[provider]?.status, provider: provider) { return "" }
                return provider == Provider.grok.id
                    ? GrokLimits.emptyStripText(enabled: grokLimits, installed: grokInstalled)
                    : OpenCodeLimits.emptyStripText(enabled: opencodeLimits, installed: opencodeInstalled)
            }
            return panelAccountUsage.isEmpty ? "No visible account limits" : ""
        }
        return LimitsStatus.emptyStripText(limitsStatus, oauthLimits: oauthLimits)
    }

    /// The orange block over the strip when the last poll brought no figures, or nil while there
    /// is nothing to explain. A lasting state is not a block but a row of the strip (panelCalmRows):
    /// a block that never goes away teaches the reader to ignore the real ones.
    func panelLimitsNotice(now: Double, provider: String = "claude") -> PanelLimitsNotice? {
        guard let notice = limitsNotice(now: now, provider: provider), !notice.calm else { return nil }
        return PanelLimitsNotice(provider: provider, title: notice.title, hint: notice.hint,
                                 offerSignIn: notice.offerSignIn)
    }

    /// The lasting states, each one quiet row in the strip ("Antigravity · Not available in your
    /// region") in place of the provider's group, even when old figures are on disk: see
    /// LimitsStrip.init.
    func panelCalmRows(now: Double) -> [LimitCalmRow] {
        Provider.limitsOrder.compactMap { agent in
            limitsNotice(now: now, provider: agent.id).flatMap { LimitCalmRow($0, provider: agent.id) }
        }
    }

    /// What the last poll of `provider` has to explain, calm or not.
    private func limitsNotice(now: Double, provider: String) -> LimitsNotice? {
        guard agentDisplay.inPanel(provider) else { return nil }
        switch provider {
        case Provider.codex.id:
            return LimitsStatus.notice(codexLimitsStatus, oauthLimits: codexLimits,
                                       figuresTs: codexWindows?.ts, now: now, provider: provider)
        case Provider.antigravity.id:
            // Without agy nothing is asked, so a status file left from before it was removed has
            // nothing current to say.
            return LimitsStatus.notice(antigravityLimitsStatus,
                                       oauthLimits: antigravityLimits && antigravityInstalled,
                                       figuresTs: antigravityWindows?.ts, now: now, provider: provider)
        case Provider.grok.id, Provider.opencode.id:
            let state = slowLimits[provider]
            return LimitsStatus.notice(state?.status, oauthLimits: slowLimitsOn(provider),
                                       figuresTs: state?.windows?.ts, now: now, provider: provider)
        case Provider.cursor.id:
            // Cursor's figures come with the service usage, whose block under the strip explains a
            // failure; there is no limits status to read.
            return nil
        default:
            return LimitsStatus.notice(limitsStatus, oauthLimits: oauthLimits,
                                       figuresTs: limits?.ts, now: now, provider: provider)
        }
    }

    static func age(of ts: Double, now: Double) -> String {
        LimitsNote.age(of: ts, now: now)
    }

    // MARK: reset odds

    /// nil while the switch is off, so the card is absent rather than empty.
    func panelResetOdds(now: Double) -> PanelResetOdds? {
        let agents = agentDisplay
        guard resetOddsOn, Provider.all.contains(where: { agents.inPanel($0.id) }) else { return nil }
        let look = ResetOddsLook(odds: resetOdds, fetchedAt: resetOddsFetchedAt, problem: resetOddsProblem, now: now)
        let rows = look.products.filter { agents.inPanel($0.id) }
            .map { Self.resetOddsRow($0, agent: Provider.named($0.id), now: now) }
        return PanelResetOdds(state: look.state, rows: rows, stale: look.stale, note: look.note)
    }

    static func resetOddsRow(_ p: ResetOddsProduct, agent: Provider, now: Double) -> PanelResetOddsRow {
        PanelResetOddsRow(provider: agent.id, title: agent.title, glyph: agent.glyph,
                          p24: p.p24, p48: p.p48, p7d: p.p7d,
                          lastReset: ResetOddsFeed.lastReset(p.lastRegular, now: now),
                          counts: ResetOddsFeed.countsLine(total: p.total, last30d: p.last30d),
                          banked: ResetOddsFeed.bankedLine(banked: p.lastBanked, regular: p.lastRegular))
    }

    /// How tall the panel's scrolling half may get, measured rather than guessed: the screen the
    /// status item is on, minus the menu bar it hangs from and the fixed chrome around the list.
    /// A constant here would be a guess about someone else's display, and when it ran long the
    /// panel's top edge got pushed up off the icon to make room.
    func panelContentCap(strip: LimitsStrip, now: Double) -> CGFloat {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        let available = (screen?.visibleFrame.height ?? 600)
            - Self.panelChromeHeight - panelStripExtra(strip: strip, now: now)
        return max(PanelTheme.minContentHeight, available)
    }

    /// Everything above the tabs that comes and goes: the limits strip, the service blocks under
    /// it and the reset-odds card. Without it the list is allowed to grow into space they have
    /// taken, and a long session list pushes the panel's top edge up off the icon it hangs from.
    ///
    /// Numbers rather than a measurement because the cap is computed before any of it is laid out.
    /// The strip counts itself from its groups and rows (LimitsStrip.height), so a fourth row or a
    /// third provider is reserved the moment it appears.
    ///
    /// The orange blocks of Antigravity, Grok and OpenCode Go are counted too, unlike Claude's and
    /// Codex's: theirs come and go with a failed poll, while these can fail the same way for hours.
    /// Their calm states are rows of the strip and already in its height.
    func panelStripExtra(strip: LimitsStrip, now: Double) -> CGFloat {
        // The reset-odds card sits above the scrolling half too, one line folded and a block per
        // provider unfolded.
        let open = panelStore.expanded.contains(PanelStore.resetOddsID)
        let odds = panelVisibility.chance ? panelResetOdds(now: now)?.cardHeight(open: open) ?? 0 : 0
        guard panelVisibility.limits else { return odds }
        let blocks = panelAccountUsage.values.reduce(CGFloat(0)) { height, status in
            if case .ready(let data, _) = status { return height + 29 + CGFloat(data.metrics.count * 18) }
            return height + 54
        }
        let notices = [Provider.antigravity, .grok, .opencode]
            .filter { panelLimitsNotice(now: now, provider: $0.id) != nil }
        return odds + blocks + strip.height + CGFloat(notices.count) * AntigravityLimits.noticeHeight
    }

    /// The banner, the tabs and the footer, plus the gap under the menu bar. Deliberately generous:
    /// over-reserving costs a little scrolling, under-reserving costs the panel its anchor.
    ///
    /// 277 until the strip became rows, less the one row of tiles it used to include: 6 + an 11pt
    /// name + 2 + a 17pt figure + 2 + 2 and an 8pt bar + 2 + an 11pt reset + 7, 68pt. Worked out
    /// from the old tile's frames, not measured; the strip is now counted in full by
    /// panelStripExtra, and the footer no longer takes a line of its own for the limits' ages.
    static let panelChromeHeight: CGFloat = 209

    // MARK: MCP

    func panelServer(_ server: MCPServer) -> PanelServer {
        // Asked once, of the server's own agent: the spinner and the word beside it share a slot,
        // and when the word was asked of Claude's model alone, a Codex server just switched on
        // turned its spinner next to "next session".
        let checking = model(of: server.provider).isChecking(server.name, backendBusy: mcpChecking)
        return PanelServer(
            id: server.provider + ":" + server.name,
            serverName: server.name,
            provider: server.provider,
            name: mcpShortName(server.name),
            state: server.state,
            tail: server.tail(checking: checking),
            enabled: !server.disabled,
            checking: checking,
            prefix: server.toolPrefix,
            tip: serverTip(server),
            tools: server.tools.map { tool in
                PanelTool(name: tool.name,
                          help: Self.toolHelp(tool, prefix: server.toolPrefix),
                          enabled: tool.enabled)
            })
    }

    /// Everything the old hover card said, as one string. Composed here, once per rebuild of the
    /// MCP picture, rather than in the row: a row rebuilds its body on every publish, and an
    /// expanded server with a hundred tools was re-concatenating a hundred of these a second.
    ///
    /// The identifier line carries the REAL full tool name, which is what a permissions.deny rule
    /// has to match — for a plugin or a claude.ai connector that is not the display name.
    private static func toolHelp(_ tool: MCPTool, prefix: String) -> String {
        var text = MCPServer.fullToolName(prefix: prefix, tool: tool.name)
        if !tool.doc.isEmpty { text += "\n\n" + tool.doc }
        if !tool.params.isEmpty {
            text += "\n\nParameters\n" + tool.params.map { p in
                p.name + (p.required ? "*" : "") + (p.type.isEmpty ? "" : " (\(p.type))")
                    + (p.doc.isEmpty ? "" : ": " + p.doc)
            }.joined(separator: "\n")
        }
        return text
    }

    private func serverTip(_ server: MCPServer) -> String {
        let name = server.name
        switch server.state {
        case "ok": return server.project.map { "\(name) — project \($0)" } ?? name
        case "pending" where server.needsApproval:
            return name + "\nConfigured in this project's .mcp.json, which came with the"
                + " repository. Claude Code asks once before trusting a server from there, and"
                + " this app does not start it — or read its tools — until you have said yes."
                + "\nRun /mcp in that project to decide."
        case "pending":
            return name + "\nSwitched on. Claude Code builds a session's list of servers when the"
                + " session starts, so one that is already open keeps what it had."
                + "\nThe tool count returns here once the check finishes."
        // The project belongs here most of all. One name is one row (settings.json addresses a
        // server by serverName alone), so when two open projects both configure a `db`, the row
        // takes the worse of the two states — and "failed" without a project name leaves the user
        // checking the wrong repository.
        default:
            return name + " · " + server.status + (server.project.map { "\nproject \($0)" } ?? "")
        }
    }

    /// The command that resets the network-volume permission, offered beside an EPERM error.
    var networkVolumeResetCommand: String {
        "tccutil reset SystemPolicyNetworkVolumes "
            + (Bundle.main.bundleIdentifier ?? "io.github.infinityscripter.claude-control-bar")
    }

    // MARK: update

    /// The banner across the top of the panel, or nil when this copy is current.
    ///
    /// Which of them, and in what order they are checked, is decided in
    /// Sources/Model/UpdateOffer.swift.
    func panelUpdate() -> PanelUpdate? {
        switch updateOffer() {
        case .none:
            return nil
        case .restart(let version):
            return PanelUpdate(kind: .restart, version: version, stage: nil)
        case .available(let version):
            return PanelUpdate(kind: .available, version: version, stage: updateStage)
        }
    }
}
