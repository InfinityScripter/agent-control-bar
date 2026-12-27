import Combine
import SwiftUI

// What the panel draws, as plain values, plus the actions its controls perform.
//
// The panel is SwiftUI and the app's state lives on an NSObject that a 2.5 Hz timer rewrites, so
// something has to stand between them. This is that something, and it is deliberately a SNAPSHOT
// rather than a set of bindings the way SettingsStore is: a setting is one value a control owns,
// while this is a picture assembled from three sources (state.d, limits.json, mcp.json) that
// changes under the panel while it is open.
//
// Publishing only on a real change is the whole point of making these types Equatable. Without it
// every tick would redraw the panel four times a second whether or not a single figure moved —
// which is the one thing the old menu never did, because NSMenu would not let it.
final class PanelStore: ObservableObject {
    private weak var controller: StatusController?

    @Published private(set) var snapshot = PanelSnapshot()
    /// Which tab is showing. Held here rather than in the view so it survives the panel closing:
    /// someone who went to MCP to switch a server off expects to still be there next time.
    @Published var tab: PanelTab = .sessions { didSet { if tab != oldValue { highlight.clear() } } }
    @Published var liveQuery = "" { didSet { highlight.clear() } }
    /// An explicit request for Live also resets the history picker and scroll position.
    @Published private(set) var liveRequest = 0
    @Published var sessionView: PanelSessionView = .live { didSet { if sessionView != oldValue { highlight.clear() } } }
    let highlight = PanelHighlight()
    /// "Show" under the list: idle sessions hidden for their age are listed until the panel closes.
    private var showsIdle = false
    /// The rows whose detail is expanded, by row id. Cleared when the panel closes.
    @Published var expanded: Set<String> = []

    /// The chosen pets' frames, by provider. Not in the snapshot and not published: a decoded
    /// picture is not a value to compare 2.5 times a second, and what actually changes — which pet
    /// was picked — is `snapshot.petID` and `snapshot.codexPetID`, whose change redraws the rows.
    private var petAtlases: [String: PetAtlas] = [:]

    /// The pet a row of this provider draws, or nil where there is none to draw.
    func petAtlas(of provider: String) -> PetAtlas? { petAtlases[provider] }

    /// What the cached MCP half was built from. Rebuilding it is by far the most expensive thing
    /// a refresh can do — every server and every tool, ~1100 allocations on a machine with a dozen
    /// servers — and at 2.5 Hz almost every refresh would rebuild a picture that had not moved,
    /// including while the Sessions tab is showing and nothing reads it at all.
    private struct MCPKey: Equatable {
        let revision: Int?
        /// Nil while Codex servers are left out of the list.
        let codexRevision: Int?
        let checking: Bool
        let showingChange: Bool
        let agents: AgentDisplay
        let refusal: SwitchRefusal?
    }
    private var mcpKey: MCPKey?
    private var mcpCache = PanelMCP()

    /// The update banner minus its progress text. `panelUpdate()` reads the installed bundle's
    /// Info.plist off disk to answer "is a newer copy already here", which must not happen 2.5
    /// times a second; only the stage moves that fast, and it is filled in per refresh.
    private var updateBase: PanelUpdate?

    init(controller: StatusController) { self.controller = controller }

    #if PANEL_PREVIEW
    init(snapshot: PanelSnapshot) { self.snapshot = snapshot }
    #endif

    /// Re-read everything and publish if anything moved. Called from the tick while the panel is
    /// open, and once as the panel opens.
    func refresh() {
        guard let controller else { return }
        let key = MCPKey(revision: controller.claudeCodeInUse ? controller.mcp.revision : nil,
                         codexRevision: controller.codexServers ? controller.codexMCP.revision : nil,
                         checking: controller.mcpChecking,
                         showingChange: controller.mcp.freshChange() != nil,
                         agents: controller.agentDisplay,
                         refusal: controller.mcpSwitchRefusal)
        if mcpKey != key {
            mcpCache = PanelMCP(controller, claudeInUse: key.revision != nil)
            mcpKey = key
        }
        // Both agents, every refresh: the controller keeps them by pet id, so the common case of
        // one pet for both is one atlas asked for twice rather than two decoded pictures.
        petAtlases = ["claude": controller.petAtlas(of: "claude"),
                      "codex": controller.petAtlas(of: "codex")].compactMapValues { $0 }
        let next = PanelSnapshot(controller, mcp: mcpCache, update: stagedUpdate(controller),
                                 showIdle: showsIdle)
        if let selected = next.visibility.selectedTab(tab), selected != tab { tab = selected }
        // Settings can stop offering the history the tab was left on.
        if (sessionView == .claude && !next.offersClaudeHistory)
            || (sessionView == .codex && !next.offersCodexHistory) { sessionView = .live }
        if next != snapshot { snapshot = next }
    }

    /// Re-asks the disk questions the banner depends on. Called when the panel opens, which is the
    /// only moment a bundle could have been replaced without this process noticing.
    func refreshUpdateBase() {
        updateBase = controller?.panelUpdate()
    }

    private func stagedUpdate(_ c: StatusController) -> PanelUpdate? {
        guard let base = updateBase else { return nil }
        return PanelUpdate(kind: base.kind, version: base.version, stage: c.updateStage)
    }

    /// Both switches are pure forwards: the controller answers the click locally before the
    /// backend has caught up and republishes, so the switch moves under the finger rather than at
    /// the end of a check that takes half a minute. Nothing here writes to the MCP model — that
    /// direction is closed off in .claude/rules/architecture.md.
    func setServer(_ server: PanelServer, enabled: Bool) {
        controller?.setMCPServer(server.serverName, provider: server.provider, enabled: enabled)
    }

    func setTool(server: PanelServer, tool: String, enabled: Bool) {
        controller?.setMCPTool(server: server.serverName, tool: tool, prefix: server.prefix,
                               provider: server.provider, enabled: enabled)
    }

    /// The switcher's pick. Written through the controller like every other setting, so the
    /// choice is remembered between opens, and republished at once so the strip moves under the
    /// finger rather than at the next tick.
    func selectLimitsProvider(_ provider: String) {
        controller?.applyLimitsProvider(provider)
        refresh()
    }

    func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    func showIdle() {
        showsIdle = true
        refresh()
    }

    func prepareToOpen(showLive: Bool) {
        expanded.removeAll()
        showsIdle = false
        liveQuery = ""
        if showLive {
            tab = .sessions
            sessionView = .live
            liveRequest += 1
        }
    }

    var liveSearch: LiveSessionSearch { LiveSessionSearch(snapshot.sessions, query: liveQuery) }

    /// Runs one of the panel's keys. False when Live is not on screen or no row is highlighted,
    /// and then the key goes on to whatever has the focus.
    func perform(_ key: PanelKey) -> Bool {
        guard tab == .sessions, sessionView == .live, snapshot.visibility.sessions else { return false }
        let search = liveSearch
        switch key {
        case .up, .down:
            guard let row = search.row(after: highlight.id, down: key == .down) else { return false }
            highlight.moveByKey(to: row.id)
            // The arrows move a colour, not the VoiceOver cursor, so the pick has to be said.
            NSAccessibility.post(element: NSApp.keyWindow ?? NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: row.spokenPick,
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
            return true
        case .open, .showDetails, .hideDetails:
            guard let row = search.rows.first(where: { $0.id == highlight.id }) else { return false }
            switch key {
            case .showDetails: expanded.insert(row.id)
            case .hideDetails: expanded.remove(row.id)
            default: openSession(row)
            }
            return true
        }
    }

    /// The waiting-for-authorisation list is expandable like any row, so it uses the same set
    /// rather than a second piece of state with its own animation gate. No server can collide
    /// with it: a server id is its name, and a name never contains a space.
    static let waitingAuthID = "waiting for authorisation"
    static let resetOddsID = "reset-odds"

    func openResetOddsSite() { controller?.closePanel(); controller?.openResetOddsSite() }

    /// Republished at once rather than at the next tick: the scroll cap depends on whether the
    /// card is open, and for that tick the unfolded card would stand on the old cap and push the
    /// panel's top edge up off its icon.
    func toggleResetOdds() {
        toggleExpanded(Self.resetOddsID)
        refresh()
    }

    func answer(_ ask: PermissionAsk, allow: Bool) { controller?.answer(ask, allow: allow) }

    func dismissSession(_ session: PanelSession) {
        controller?.dismissSession(session)
        if !snapshot.sessions.contains(where: { $0.id == session.id }) { expanded.remove(session.id) }
    }

    func openSession(_ session: PanelSession) {
        // With no recorded window the row still has a useful destination in this panel.
        guard session.canOpen else {
            toggleExpanded(session.id)
            return
        }
        controller?.closePanel()
        controller?.openSession(session.id)
    }

    func refreshClaudeHistory() { controller?.refreshClaudeHistory() }

    func openClaudeHistoryThread(_ thread: ClaudeHistory.Thread) -> Bool {
        controller?.openClaudeHistoryThread(thread) ?? false
    }

    func copyClaudeResumeCommand(_ thread: ClaudeHistory.Thread) -> Bool {
        controller?.copyClaudeResumeCommand(thread) ?? false
    }

    func refreshCodexHistory() { controller?.refreshCodexHistory() }

    func openCodexHistoryThread(_ thread: CodexHistory.Thread, completion: @escaping (Bool) -> Void) {
        guard let controller else { completion(false); return }
        controller.openCodexHistoryThread(thread, completion: completion)
    }

    func copyCodexResumeCommand(_ thread: CodexHistory.Thread) -> Bool {
        controller?.copyCodexResumeCommand(thread) ?? false
    }

    func openClaude() {
        controller?.closePanel()
        controller?.openClaude()
    }

    /// The copy that is running, selected in the Finder, ready to be dragged to Applications.
    func revealApp() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }

    func checkMCPNow() { controller?.refreshMCP() }
    /// Stays open: the block the button sits in is what reports the answer.
    func checkHooks() { controller?.checkHooks() }
    /// Both stay open for the same reason — the block is the answer. Revealing the hooks file does
    /// bring the Finder forward, which closes the panel by itself; nothing is closed here, so a
    /// user who cancels out of the Finder still has the block in front of them.
    func approveCodexHooks() { controller?.approveCodexHooks() }
    func revealCodexHooks() { controller?.revealCodexHooks() }
    /// Same again: Terminal coming forward closes the panel by itself, and an open that failed
    /// leaves the block, button and all, in front of the user.
    func signInClaude() { controller?.signInClaude() }
    func openConfig(of provider: String) { controller?.closePanel(); controller?.openConfig(of: provider) }
    func openSettings() { controller?.closePanel(); controller?.openSettingsWindow() }
    func openSettings(at page: SettingsPage) {
        controller?.settingsStore.navigation.select(page)
        openSettings()
    }
    func openUsage() { controller?.closePanel(); controller?.openUsageWindow() }
    func openFilesPrivacySettings() { controller?.closePanel(); controller?.openFilesPrivacySettings() }
    func showWhatsNew() { controller?.closePanel(); controller?.showWhatsNewLatest() }
    func quit() { controller?.quit() }

    /// The banner's own action, one per shape. The panel stays open for `.available`: the download
    /// reports its progress into the banner, and closing the panel would hide the only thing that
    /// says the click landed.
    func installUpdate() { controller?.installLatestUpdate() }
    func restartIntoInstalled() { controller?.closePanel(); controller?.restartIntoInstalledCopy() }

    /// The `tccutil` line that clears this app's network-volume decision, and the button that
    /// hands it over. Not run for the user: it resets a privacy decision, and that is theirs to
    /// make in a terminal they can read first.
    var resetCommand: String { controller?.networkVolumeResetCommand ?? "" }
    func copyResetCommand() { copyToPasteboard(resetCommand) }

    func showInFinder(_ session: PanelSession) {
        controller?.closePanel()
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.detail.cwd)
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// What the Sessions tab lists: the sessions running now, or one agent's history.
enum PanelSessionView { case live, claude, codex }

/// The Live row under the pointer or the arrow keys. An object of its own: only the rows'
/// backgrounds watch it, so moving it does not lay the whole panel out again.
final class PanelHighlight: ObservableObject {
    @Published var id: String?
    /// The row a key has just moved to, for the list to scroll to.
    let keyMoves = PassthroughSubject<String, Never>()
    /// Where the pointer stood when the keyboard last changed the list.
    private var pointerAtKey: NSPoint?

    func moveByKey(to id: String) {
        self.id = id
        pointerAtKey = NSEvent.mouseLocation
        keyMoves.send(id)
    }

    func clear() {
        id = nil
        pointerAtKey = NSEvent.mouseLocation
    }

    /// The list moves under a pointer that stands still, and that is not a choice of a row.
    func hover(_ id: String, inside: Bool) {
        guard NSEvent.mouseLocation != pointerAtKey else { return }
        pointerAtKey = nil
        if inside {
            if self.id != id { self.id = id }
        } else if self.id == id {
            self.id = nil
        }
    }
}

// MARK: - the picture

/// How the strip shows more than one provider. A setting rather than a decision taken here
/// because the two answers are both right and for different people: someone watching two agents
/// at once wants both rows on screen, someone who mostly uses one wants the figures big and the
/// other provider one click away. With a single provider the two look identical — there is
/// nothing to stack and nothing to switch between — so the setting only starts to mean anything
/// once a second provider has figures of its own.
enum PanelLimitsLayout: String, CaseIterable, Identifiable {
    case rows, switcher

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rows:     return "Rows"
        case .switcher: return "Switcher"
        }
    }

    var detail: String {
        switch self {
        case .rows:
            return "Every provider at once, a group of rows each. Everything is on screen; the"
                + " strip grows by a group for each."
        case .switcher:
            return "One provider at a time, picked at the top of the strip. The figures get the"
                + " full width; every other provider is one click away."
        }
    }
}

struct PanelSnapshot: Equatable {
    var visibility = PanelVisibility()
    /// The panel's width, still the `boxWidth` knob in uiconfig.json that the menu honoured. It is
    /// read per refresh because the file is meant to be edited while the app runs.
    var width: CGFloat = PanelTheme.width
    /// How tall the scrolling half may get on the screen this panel opens on.
    var contentCap: CGFloat = PanelTheme.minContentHeight
    var maximumHeight = PanelLayout.maximumHeight(visibleHeight: 600)
    var sessions: [PanelSession] = []
    var hiddenIdle = 0
    var offersClaudeHistory = false
    var claudeHistory: ClaudeHistoryState = .idle
    /// Running Claude chats a history row may focus instead of offering to resume them.
    var liveClaudeIDs: Set<String> = []
    var focusableClaudeIDs: Set<String> = []
    /// Running chats of a hidden model service: Live leaves them out, so history must too.
    var hiddenLiveClaudeIDs: Set<String> = []
    var offersCodexHistory = false
    var codexHistory: CodexHistoryState = .idle
    var liveCodexIDs: Set<String> = []
    var hiddenModelServices: Set<ModelService> = []
    var accountUsage: [ModelService: ServiceUsageBoard.Status] = [:]
    var sessionDismissalError: String?
    /// True when there is no live session but the desktop app is up — the panel offers a way back
    /// in rather than showing an empty tab.
    var offerOpenClaude = false
    /// False for a copy outside Applications, which the empty list asks to be moved there.
    var installedCopy = true
    /// True when Codex is skipping this app's hooks for want of trust AND no Codex session is
    /// showing. Both halves matter: the missing rows are the symptom a reader is looking at, and
    /// without the second half the line would appear beside Codex rows that are plainly there —
    /// which happens while one hook of the set is still waiting to be approved.
    var codexHooksBlocked = false
    /// How many of this app's hooks Codex is still skipping. Shown as a number because it is the
    /// one thing that makes the block checkable against what Codex itself puts on screen: a review
    /// screen listing eight and a panel saying eight are the same fact, and a panel that only said
    /// "some" would leave the reader to wonder whether it meant theirs.
    var codexHooksUntrusted = 0
    /// True while the block's own Approve is running.
    var codexHooksChecking = false
    /// The last Approve got no answer out of Codex.
    var codexApproveFailed = false
    /// What is wrong with this app's own hooks, when something is. Every row in the Sessions tab
    /// comes out of files those hooks write, so without this a failed install looked exactly like
    /// a machine with nothing running on it. Shown whether or not rows are there: a node that broke
    /// mid-session leaves the rows it already had, frozen, and they need the explanation too.
    var hooks: PanelHooks?
    /// The limits strip: one group of rows per provider that has figures, the calm one-line
    /// states, the footer's age line, and why the strip is empty when it is. A provider with no
    /// figures is absent rather than drawn empty: an empty bar reads as "you have not used it",
    /// which is not what "no data" means. Laid out and measured in LimitsStrip.
    var limits = LimitsStrip()
    /// Why a provider's last check brought no figures, when that needs attention: drawn over the
    /// strip, with the old figures left in place under it, in the strip's provider order. None
    /// while the checks succeed or are off. A lasting state ("not available in your region") is
    /// not a block but a row of the strip, see LimitCalmRow.
    var limitsNotices: [PanelLimitsNotice] = []
    /// The Settings choice; which group the switcher shows is the strip's own `shown`.
    var limitsLayout: PanelLimitsLayout = .rows
    /// The reset-odds card under the strip; nil while its switch in Settings is off.
    var resetOdds: PanelResetOdds? = nil
    /// Which pet the session rows draw, or "" for none — one per agent. In the snapshot rather
    /// than read from the setting at the row, so the whole panel changes pets in one redraw
    /// instead of row by row.
    var petID = ""
    var codexPetID = ""
    var mcp = PanelMCP()
    var update: PanelUpdate?
}

struct PanelResetOdds: Equatable {
    let state: String
    let rows: [PanelResetOddsRow]
    let stale: Bool
    let note: String
}

struct PanelResetOddsRow: Equatable, Identifiable {
    let provider: String
    let title: String
    let glyph: String
    let p24: Int?
    let p48: Int?
    let p7d: Int?
    /// "today", "1d ago", "22d ago".
    let lastReset: String?
    /// "53 resets tracked · 5 in last 30 days".
    let counts: String?
    /// "Banked reset handed out Sep 22", only while that is newer than the last regular reset.
    let banked: String?

    var id: String { provider }
}

/// The hooks warning: what is wrong, why, and what usually fixes it.
struct PanelHooks: Equatable {
    let title: String
    let reason: String
    let hint: String?
    /// A look is running right now, so the button says so instead of offering another.
    let checking: Bool
}

/// The orange block over the strip. Only a state that needs action or reports a failure becomes
/// one; a calm state is a row of the strip (LimitCalmRow).
struct PanelLimitsNotice: Equatable, Identifiable {
    let provider: String
    let title: String
    let hint: String
    let offerSignIn: Bool

    var id: String { provider }
}

struct PanelMCP: Equatable {
    /// Servers that answered, out of the servers that are switched on. The tab badge and the
    /// section title show the same pair — they used to be one string parsed back apart, and the
    /// badge counted every row instead, so the header said 10 of 11 while the tab said 10/15.
    var live = 0
    var visible = 0
    var toolsLine = ""
    var configProviders: [Provider] = []
    /// What moved in the last 45 seconds, already worded. nil once it has aged out.
    var change: String?
    var changeIsBad = false
    var groups: [PanelServerGroup] = []
    var waitingAuth: [String] = []
    var error: String?
    /// The last switch the backend did not apply; nil once one takes or the panel is closed.
    var refusal: SwitchRefusal?
    /// An EPERM error is macOS's network-volume permission in practice, and it has its own fix.
    var errorIsPermission = false
    var checking = false
    var summary: String { visible > 0 ? "\(live) of \(visible) connected" : "MCP servers" }
    var isEmpty: Bool { groups.isEmpty && waitingAuth.isEmpty && error == nil && refusal == nil }

    /// How many server rows precede a group, so a staggered entrance counts down the whole list.
    func rowsBefore(group index: Int) -> Int {
        groups.prefix(index).reduce(0) { $0 + $1.servers.count }
    }
}

struct PanelServerGroup: Equatable, Identifiable {
    let id: String
    let title: String
    let servers: [PanelServer]
}

struct PanelServer: Equatable, Identifiable {
    /// "<provider>:<name>". The provider is in here because both agents can have a server of the
    /// same name, and a list identity that collides makes SwiftUI reuse the wrong row.
    let id: String
    /// The full name, which is what the agent's own config addresses and what the toggle passes
    /// back — never the shortened display name.
    let serverName: String
    /// Which agent configures this server. The switch is routed by it: the two are asked to
    /// change their own config by entirely different commands.
    let provider: String
    let name: String
    let state: String
    /// The right-hand column: a tool count, or the reason there is no count.
    let tail: String
    let enabled: Bool
    let checking: Bool
    let prefix: String
    let tip: String
    let tools: [PanelTool]
}

struct PanelTool: Equatable, Identifiable {
    let name: String
    /// Everything the hover card used to say, composed once here rather than on every redraw of
    /// every visible row: the real full tool name, what it does, and its parameters.
    let help: String
    let enabled: Bool

    var id: String { name }
}

/// The one banner the panel is allowed to show above the tabs, in the two shapes an out-of-date
/// copy can take: a release to fetch, and one already on disk waiting for a restart.
struct PanelUpdate: Equatable {
    enum Kind: Equatable { case available, restart }

    let kind: Kind
    let version: String
    /// "Downloading… 43%" while an install is running; nil when it has not started.
    let stage: String?
}

// MARK: - assembling it

extension PanelSnapshot {
    /// The MCP half and the update banner are handed in rather than built here: both are cached by
    /// the store, because both answer questions that cost far more than a tick is worth (walking
    /// every server and tool; reading the installed bundle's Info.plist off disk).
    init(_ c: StatusController, mcp: PanelMCP, update: PanelUpdate?, showIdle: Bool) {
        let now = Date().timeIntervalSince1970
        let agents = c.agentDisplay
        visibility = c.panelVisibility
        if !Provider.all.contains(where: { agents.inPanel($0.id) }) { visibility.mcp = false }
        width = c.boxWidth
        maximumHeight = PanelLayout.maximumHeight(visibleHeight: c.panelScreen?.visibleFrame.height ?? 600)
        // The strip first: the list's height cap is the screen less everything fixed, and the
        // strip's height is counted from the groups and rows it is about to draw — from the same
        // `now`, so the two cannot disagree about a window that rolls over between them.
        limits = c.panelLimitsStrip(now: now)
        contentCap = c.panelContentCap(strip: limits, now: now)
        (sessions, hiddenIdle) = c.panelSessions(now: now, showIdle: showIdle)
        hiddenModelServices = agents.hiddenServices
        accountUsage = c.panelAccountUsage
        offersClaudeHistory = agents.inPanel(Provider.claude.id)
        claudeHistory = c.claudeHistory
        if case .loaded = claudeHistory {
            let running = c.sessions.values.filter { $0.provider == Provider.claude.id }
            let (hidden, shown) = (running.filter { agents.hiddenServices.contains($0.modelService) },
                                   running.filter { !agents.hiddenServices.contains($0.modelService) })
            liveClaudeIDs = Set(shown.map(\.id))
            focusableClaudeIDs = Set(shown.filter(\.hasFocusTarget).map(\.id))
            hiddenLiveClaudeIDs = Set(hidden.map(\.id))
        }
        offersCodexHistory = agents.inPanel(Provider.codex.id) && c.codexInstalled
        codexHistory = c.codexHistory
        if case .loaded = codexHistory {
            liveCodexIDs = Set(c.sessions.values.lazy.filter { $0.provider == Provider.codex.id }.map(\.id))
        }
        sessionDismissalError = c.sessionDismissalError
        offerOpenClaude = SessionRows.offersOpenClaude(rows: sessions.count, desktopRunning: c.desktopRunning,
                                                       agents: agents)
        installedCopy = c.isInstalledCopy
        // Every session the app knows about, not the rows above — SessionRows says why.
        codexHooksBlocked = SessionRows.codexHooksBlocked(untrusted: c.codexHooksUntrusted, agents: agents,
                                                          sessions: Array(c.sessions.values))
        codexHooksUntrusted = c.codexHooksUntrusted
        codexHooksChecking = c.codexHooksChecking
        codexApproveFailed = c.codexApproveFailed
        hooks = c.panelHooks()
        limitsNotices = Provider.limitsOrder.compactMap { c.panelLimitsNotice(now: now, provider: $0.id) }
        limitsLayout = c.limitsLayout
        resetOdds = c.panelResetOdds(now: now)
        petID = c.petID
        codexPetID = c.codexPetID
        self.mcp = mcp
        self.update = update
    }
}

extension PanelMCP {
    init(_ c: StatusController, claudeInUse: Bool) {
        // Taken once. `MCPModel.visible` filters the server array on every read, and the four
        // figures below used to ask for it four times — five throwaway arrays per refresh, each
        // copy retaining every server's nested tool list.
        // Both agents in one picture. Concatenated rather than merged by name: two agents can
        // have a server of the same name, and they are two different servers.
        // Each agent's half only while the agent setting shows that agent: a Codex-only panel
        // listing Claude's servers would be the one place the other agent was still in view.
        let agents = c.agentDisplay
        // Claude's half also needs Claude Code: without it the last picture is never refreshed.
        let claudeShown = agents.inPanel(Provider.claude.id) && claudeInUse
        let codexShown = c.codexServers && agents.inPanel(Provider.codex.id)
        if claudeShown { configProviders.append(.claude) }
        if codexShown { configProviders.append(.codex) }
        let shown = (claudeShown ? c.mcp.visible : []) + (codexShown ? c.codexMCP.visible : [])
        live = shown.filter { $0.state == "ok" }.count
        visible = shown.count
        // Short on purpose: the header has to fit a title, this, and two buttons across 300pt,
        // and "440 of 440 tools on" wrapped the title onto a second line.
        let on = shown.reduce(0) { $0 + $1.liveTools }
        let total = shown.reduce(0) { $0 + max($1.tools.count, $1.reportedTools ?? 0) }
        if total > 0 { toolsLine = "\(on)/\(total) \(total == 1 ? "tool" : "tools")" }
        if claudeShown, let moved = c.mcp.freshChange() {
            change = Self.wording(moved)
            changeIsBad = !moved.down.isEmpty
        }
        checking = c.mcpChecking
        refusal = c.mcpSwitchRefusal
        let all = (claudeShown ? c.mcp.servers : []) + (codexShown ? c.codexMCP.servers : [])
        groups = mcpGroups.compactMap { group in
            let servers = all
                .filter { $0.source == group.key }
                .sorted { $0.name < $1.name }
                .map { c.panelServer($0) }
            return servers.isEmpty ? nil : PanelServerGroup(id: group.key, title: group.title,
                                                            servers: servers)
        }
        waitingAuth = claudeShown ? c.mcp.waitingAuth.map(mcpShortName) : []
        // Both, joined, rather than one masking the other: when `claude mcp list` and Codex's
        // app-server fail at the same moment — a network volume unmounted, a machine asleep —
        // showing one reason and discarding the other sends the user looking in one place for a
        // problem that is in two. Claude's comes first; its failure is the one that can empty
        // the whole tab.
        let reasons = [claudeShown ? c.mcp.error : nil,
                       codexShown ? c.codexMCP.error : nil].compactMap { $0 }
        error = reasons.isEmpty ? nil : reasons.joined(separator: " · ")
        // Asked of whichever reason carries it: the buttons this unlocks reset THIS app's
        // network-volume decision, and that decision is the app's, not one agent's.
        errorIsPermission = reasons.contains { $0.contains("EPERM")
            || $0.localizedCaseInsensitiveContains("operation not permitted") }
    }

    /// The same sentence the menu's "changed:" row carried, minus its layout.
    private static func wording(_ change: MCPChange) -> String {
        var parts: [String] = []
        if !change.down.isEmpty { parts.append("↓ " + change.down.map(mcpShortName).joined(separator: ", ")) }
        if !change.up.isEmpty { parts.append("↑ " + change.up.map(mcpShortName).joined(separator: ", ")) }
        let counted = { (n: Int, word: String) in "\(n) \(n == 1 ? word : word + "s")" }
        if !change.appeared.isEmpty { parts.append("+" + counted(change.appeared.count, "server")) }
        if !change.vanished.isEmpty { parts.append("−" + counted(change.vanished.count, "server")) }
        if change.toolDelta != 0 {
            parts.append((change.toolDelta > 0 ? "+" : "−") + counted(abs(change.toolDelta), "tool"))
        }
        return parts.joined(separator: "   ")
    }
}
