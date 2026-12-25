import SwiftUI

// The two tabs. Sessions is what you look at, MCP is what you change — which is why they are two
// tabs at all: the list of servers is long enough that scrolling past it to check a session is
// the thing the old single menu got wrong.

// MARK: - Sessions

struct PanelSessionsTab: View {
    @ObservedObject var store: PanelStore
    @Environment(\.panelScroll) private var scroll

    var body: some View {
        let snapshot = store.snapshot
        VStack(spacing: 0) {
            if snapshot.offersClaudeHistory || snapshot.offersCodexHistory {
                Picker("Session view", selection: $store.sessionView) {
                    Text("Live").tag(PanelSessionView.live)
                    if snapshot.offersClaudeHistory { Text("Claude").tag(PanelSessionView.claude) }
                    if snapshot.offersCodexHistory { Text("Codex").tag(PanelSessionView.codex) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.top, 8)
            }
            switch store.sessionView {
            case .claude: PanelClaudeHistory(store: store)
            case .codex: PanelCodexHistory(store: store)
            case .live: liveSessions
            }
        }
    }

    private var liveSessions: some View {
        let search = store.liveSearch
        return VStack(spacing: 0) {
            if let hooks = store.snapshot.hooks { hooksBlock(hooks) }
            if let error = store.snapshot.sessionDismissalError {
                PanelNotice(glyph: "exclamationmark.triangle", text: error)
                    .padding(.bottom, 8)
            }
            if store.snapshot.sessions.isEmpty && store.liveQuery.isEmpty {
                if store.snapshot.hooks == nil && !store.snapshot.codexHooksBlocked {
                    emptyState
                } else if store.snapshot.offerOpenClaude {
                    openClaudeButton
                }
            } else {
                liveSearchBar(search)
                if search.rows.isEmpty {
                    PanelHistoryMessage(text: "No matching live sessions.")
                }
                ForEach(SessionActivityGroup.allCases, id: \.self) { group in
                    let rows = search.rows(in: group)
                    if !rows.isEmpty {
                        sessionGroup(group, rows: rows)
                    }
                }
                if store.snapshot.hiddenIdle > 0 { hiddenIdleButton }
            }
            if store.snapshot.codexHooksBlocked { codexHooksBlock }
        }
        .onReceive(store.highlight.keyMoves) { scroll?.scrollTo($0) }
        // A session that starts, ends or moves to another group. By the sessions and not by the
        // rows on screen: a search answers every letter at once.
        .animation(Motion.moves ? Motion.easeOut(0.15) : nil,
                   value: store.snapshot.sessions.map { [$0.id, $0.activityGroup.rawValue] })
    }

    private var hiddenIdleButton: some View {
        let count = store.snapshot.hiddenIdle
        return Button { store.showIdle() } label: {
            HStack(spacing: 4) {
                Text("\(count) idle hidden ·").foregroundStyle(.secondary)
                Text("Show").foregroundStyle(Color.accentColor)
            }
            .font(.system(size: 11, weight: .medium))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
    }

    private func liveSearchBar(_ search: LiveSessionSearch) -> some View {
        VStack(spacing: 6) {
            PanelSearchField(prompt: "Find a project, branch or agent", query: $store.liveQuery) {
                if let target = search.target {
                    Button { store.openSession(target) } label: {
                        Label("Open", systemImage: "return")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
                    .accessibilityLabel("Open \(target.name)")
                } else if store.liveQuery.isEmpty {
                    Text("⌘F").foregroundStyle(.secondary).accessibilityHidden(true)
                } else {
                    Text("\(search.rows.count) / \(store.snapshot.sessions.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .onSubmit {
                if let target = store.liveSearch.target { store.openSession(target) }
            }
            if search.hiddenAttention > 0 {
                Button { store.liveQuery = "" } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(PanelTheme.limitFigure(.warning))
                        Text("\(search.hiddenAttention) waiting outside results")
                        Spacer(minLength: 4)
                        Text("Show all").foregroundStyle(Color.accentColor)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show all sessions. \(search.hiddenAttention) waiting outside the results.")
            }
        }
        .padding(.top, 8)
    }

    private func sessionGroup(_ group: SessionActivityGroup, rows: [PanelSession]) -> some View {
        VStack(spacing: 0) {
            PanelSectionTitle(text: group.rawValue) {
                Text("\(rows.count)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            PanelCard {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, session in
                        if i > 0 { PanelHairline() }
                        PanelSessionRow(session: session, store: store)
                            .panelEntrance(i)
                            .transition(.opacity.combined(with: .offset(y: -4)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: PanelTheme.cardCorner, style: .continuous))
            }
        }
    }

    /// Codex runs only the hooks a human has approved, and the ones it is skipping are the ones
    /// that write a session file. Without this the tab is simply empty of Codex — which reads as
    /// "Codex is not running", and sends the reader looking for a fault in the wrong place
    /// entirely.
    ///
    /// This used to be one line with the explanation in a tooltip, and a tooltip is the wrong
    /// place for it twice over: it has to be hovered to be found, and what it holds is not a
    /// footnote but the two things the reader needs — what to do, and what they are being asked to
    /// trust. Somebody is about to approve eight shell commands pointing at a script in their home
    /// folder; "just approve it" is not an answer they should accept from a menu bar app, so the
    /// block says which file, and offers to open it.
    ///
    /// Worded as the thing to DO, not as "sessions are hidden": someone who has not started Codex
    /// today has no sessions to hide, and a line claiming otherwise would be its own small lie.
    private var codexHooksBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelNotice(glyph: "exclamationmark.triangle",
                        text: "Approve Codex's hooks to see its sessions")
            Text(Self.codexHooksReason(store.snapshot.codexHooksUntrusted))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            HStack(spacing: 6) {
                Button("Show file") { store.revealCodexHooks() }
                    .buttonStyle(PanelButtonStyle())
                    .help(CodexHookTrust.fileHelp)
                Button(store.snapshot.codexHooksChecking ? "Approving…" : "Approve") {
                    store.approveCodexHooks()
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(store.snapshot.codexHooksChecking)
                .help("Has Codex record its approval of this app's hooks — only these, with the "
                      + "hash Codex computes itself — then asks it again.")
            }
            .padding(.top, 2)
            if store.snapshot.codexApproveFailed {
                Text(CodexHookTrust.noAnswer)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    /// Typed constant per the code conventions, and one sentence per question: what is happening,
    /// and what to do about it. The count is Codex's own — the same number its review screen puts
    /// on screen — so the two can be checked against each other.
    private static func codexHooksReason(_ untrusted: Int) -> String {
        let n = untrusted == 1 ? "1 hook" : "\(untrusted) hooks"
        return "Review \(n) in ~/.codex/hooks.json. They read session details, token counts and Git status. "
            + "Then send a prompt in a new Codex session."
    }

    /// This app's own hooks are not installed, or the node they call does not start — the cause
    /// in full, because the fix happens somewhere this app cannot see (`brew upgrade node`, a
    /// repaired settings.json), and a button to look again once it has. The app also looks again
    /// by itself every few minutes; the button is for the person who just ran the fix.
    private func hooksBlock(_ hooks: PanelHooks) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelNotice(glyph: "exclamationmark.triangle", text: hooks.title)
            Text(hooks.reason)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            if let hint = hooks.hint {
                // As a key, so the address in it is a link.
                Text(LocalizedStringKey(hint))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            Button(hooks.checking ? "Checking…" : "Try again") { store.checkHooks() }
                .buttonStyle(PanelButtonStyle())
                .disabled(hooks.checking)
                .help("Installs the hooks again and checks for Node.js and Python")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 10)
    }

    private var emptyState: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 7) {
                Label("No live sessions", systemImage: "terminal")
                    .font(.system(size: 13, weight: .semibold))
                Text(FirstRun.emptyHint(installed: store.snapshot.installedCopy))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Group {
                        if store.snapshot.installedCopy {
                            Button("Set up agents…") { store.setUpAgents() }
                        } else if !Bundle.main.bundlePath.contains("/AppTranslocation/") {
                            // macOS runs a downloaded copy from a hidden folder of its own, and
                            // that is what Finder would show.
                            Button("Show in Finder") { store.revealApp() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    if store.snapshot.offerOpenClaude { openClaudeButton }
                }
            }
            .padding(12)
        }
        .padding(.top, 10)
    }

    private var openClaudeButton: some View {
        Button("Open Claude") { store.openClaude() }
            .buttonStyle(PanelButtonStyle())
    }
}

/// A view of its own so that the highlight redraws this and not the row (PanelHighlight).
private struct PanelRowBackground: View {
    let id: String
    let needsYou: Bool
    @ObservedObject var highlight: PanelHighlight
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let picked = highlight.id == id
        if needsYou {
            Color(nsColor: StatusController.amber).opacity(picked ? 0.30 : 0.16)
        } else {
            picked ? PanelTheme.highlightFill(scheme) : .clear
        }
    }
}

/// Marks the picked row's button as selected. Watches the highlight on its own, as the background
/// does, so that the row is not drawn again for it.
private struct PanelRowSelected: ViewModifier {
    let id: String
    @ObservedObject var highlight: PanelHighlight

    func body(content: Content) -> some View {
        content.accessibilityAddTraits(highlight.id == id ? .isSelected : [])
    }
}

struct PanelSessionRow: View {
    let session: PanelSession
    @ObservedObject var store: PanelStore

    /// Cursor, Antigravity and the other agents also spell out the agent next to the client tag.
    private var sessionOnly: Bool { !Provider.all.contains { $0.id == session.provider } }
    private var agentTitle: String { Provider.agentTitle(session.provider) }

    private var open: Bool { store.expanded.contains(session.id) }

    /// A long name is cut at this width, so the hover carries it whole, with the folder that tells two worktrees of one project apart.
    private var rowHelp: String {
        let action = session.questionLabel != nil ? Session.asyncQuestionHint
            : session.canOpen ? "Bring this session’s app to the front"
            : "No window recorded for this session"
        let path = (session.detail.cwd as NSString).abbreviatingWithTildeInPath
        return [agentTitle + " · " + session.name, path, action].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { store.openSession(session) } label: {
                    HStack(spacing: 8) {
                        marker.frame(width: 26, height: 32)
                        // The figure and the badge sit beside the NAME, not beside the pair of
                        // lines. Centred across both they took their width out of the subtitle
                        // too, and the clock at the end of it was the first thing to go:
                        // "main · Running command…" with no elapsed time at all.
                        VStack(alignment: .leading, spacing: 1) {
                            titleLine
                            statusLine
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(rowHelp)
                .modifier(PanelRowSelected(id: session.id, highlight: store.highlight))

                Button { store.toggleExpanded(session.id) } label: {
                    // The glyph is 9pt. Without a frame and a shape around it the hit area IS the
                    // drawn chevron, which is a target you have to aim at — measured: repeated
                    // clicks a couple of points off did nothing at all.
                    PanelDisclosure(open: open)
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Hide details" : "Show details")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            if let ask = session.ask {
                // By its id: another command under buttons that stayed in place is a new pair of buttons.
                PanelPermissionAsk(ask: ask, sessionName: session.name, store: store).id(ask.id)
            }

            if open {
                PanelSessionDetailView(detail: session.detail, pct: session.pct, assumed: session.assumed)
                detailActions
            }
        }
        .background(PanelRowBackground(id: session.id, needsYou: session.eff == "permission",
                                       highlight: store.highlight))
        .overlay(alignment: .leading) {
            if session.eff == "permission" {
                Capsule().fill(Color(nsColor: StatusController.amber))
                    .frame(width: 3).padding(.vertical, 9)
            }
        }
        .onContinuousHover { phase in
            if case .active = phase { store.highlight.hover(session.id, inside: true) }
            else { store.highlight.hover(session.id, inside: false) }
        }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rowAccessibilityLabel)
    }

    @ViewBuilder
    private var menu: some View {
        Button("Open") { store.openSession(session) }.disabled(!session.canOpen)
        if let command = session.resumeCommand {
            Button("Copy Resume Command") { store.copyToPasteboard(command) }
        }
        if !session.detail.cwd.isEmpty {
            Divider()
            Button("Copy Folder Path") { store.copyToPasteboard(session.detail.cwd) }
            Button("Show Folder in Finder") { store.showInFinder(session) }
        }
        Divider()
        Button("Remove from List") { store.dismissSession(session) }
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(session.name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                // A chat's title says the most at its start, a project's name often at both ends.
                .truncationMode(session.project.isEmpty ? .middle : .tail)
            if let question = session.questionLabel {
                PanelTag(text: question).fixedSize()
                    .help(Session.asyncQuestionHint)
            }
            Spacer(minLength: 0)
            if let pct = session.pct {
                Text("\(session.assumed ? "~" : "")\(pct)%")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            if sessionOnly {
                Text(session.tag.isEmpty ? agentTitle : agentTitle + " · " + session.tag)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.78))
                    .fixedSize()
            } else if !session.tag.isEmpty {
                PanelTag(text: session.tag).fixedSize()
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: 5) {
            // Two texts, not `activityText` in one. In one, a long branch cut
            // the line from its end: "codex/release-0.28.0 · Running co…",
            // and the status and the clock are what the line is read for. So
            // the project and branch give way, from their middle, and they keep their
            // width. By priority rather than a fixed size: the status word
            // is the hook's label or one of the thinking words, and a long
            // one held rigid would push the service tag off the row. Digits
            // of one width, or the clock would move the branch's cut every
            // second; it still moves when the clock gains a digit.
            HStack(spacing: 0) {
                if !session.place.isEmpty {
                    Text(session.place).truncationMode(.middle)
                    if sessionOnly { Spacer(minLength: 6) }
                    else { Text(" · ").layoutPriority(1) }
                }
                progress.monospacedDigit().layoutPriority(1)
            }
            .font(.system(size: 11, weight: session.eff == "permission" ? .semibold : .regular))
            .foregroundStyle(session.eff == "permission" ? Color.primary : Color.primary.opacity(0.78))
            .lineLimit(1)
            if let service = session.serviceLabel {
                PanelTag(text: service).fixedSize()
            }
        }
    }

    @ViewBuilder
    private var progress: some View {
        if let start = session.startedAt {
            TimelineView(.periodic(from: Date(timeIntervalSince1970: start), by: 1)) {
                Text(session.progressText(at: $0.date))
            }
        } else {
            Text(session.progressText())
        }
    }

    private var detailActions: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let command = session.resumeCommand {
                PanelCopyButton { store.copyToPasteboard(command) } label: { copied in
                    Label("Copy resume command", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(.primary)
                }
                .buttonStyle(PanelButtonStyle())
                .help("Copy the terminal command to resume this \(agentTitle) chat in its project")
            }
            Button { store.dismissSession(session) } label: {
                Text("Remove from list")
                    .foregroundStyle(sessionOnly ? Color.primary.opacity(0.78) : .secondary)
            }
            .buttonStyle(PanelButtonStyle())
            .accessibilityLabel("Remove \(session.name) from list")
            Text("Hides this status until new activity. The chat and process stay open.")
                .font(.system(size: 10))
                .foregroundStyle(sessionOnly ? Color.primary.opacity(0.78) : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
    }

    private var rowAccessibilityLabel: String {
        [agentTitle, session.tag, session.name, session.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
            + (session.pct.map { ", context \($0)%" } ?? "")
    }

    /// A chosen pet shows the session's state. Otherwise use the same mark as in Limits.
    @ViewBuilder
    private var marker: some View {
        if let atlas = store.petAtlas(of: session.provider) {
            PetView(atlas: atlas, state: session.eff, provider: session.provider)
                .overlay(alignment: .bottomTrailing) {
                    // The same pet can be chosen for both Claude and Codex.
                    if session.provider == Provider.codex.id {
                        ProviderHeaderMark(provider: session.provider, size: 11)
                    }
                }
        } else {
            ProviderHeaderMark(provider: session.provider, size: 18)
                .overlay(alignment: .bottomTrailing) {
                    if session.working {
                        PanelSpinner().offset(x: 5, y: 5).accessibilityHidden(true)
                    }
                }
        }
    }
}

/// The whole command and its two answers. Mouse only: no key of the panel's presses them.
private struct PanelPermissionAsk: View {
    let ask: PermissionAsk
    let sessionName: String
    @ObservedObject var store: PanelStore
    // Not the State attribute: see PanelEntrance.
    private let moved = State(initialValue: Moved())

    /// When the buttons were last put somewhere else. A class, so that noting it redraws nothing.
    private final class Moved { var at = Double.infinity }

    init(ask: PermissionAsk, sessionName: String, store: PanelStore) {
        self.ask = ask
        self.sessionName = sessionName
        self.store = store
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func answer(allow: Bool) {
        guard PermissionAsk.takesClick(at: now, movedAt: moved.wrappedValue.at) else { return }
        store.answer(ask, allow: allow)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ask.command)
                .font(.system(size: 11, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button { answer(allow: true) } label: { Text("Allow once").foregroundStyle(.primary) }
                    .accessibilityLabel("Allow once, \(sessionName)")
                    .focusable(false)
                Button { answer(allow: false) } label: { Text("Deny").foregroundStyle(.primary) }
                    .accessibilityLabel("Deny, \(sessionName)")
                    .focusable(false)
            }
            .buttonStyle(PanelButtonStyle())
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { moved.wrappedValue.at = now }
                    .onChange(of: geo.frame(in: .global).origin) { _ in moved.wrappedValue.at = now }
            })
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
    }
}

/// What the row cannot carry: the context gauge with real token figures, the session totals a
/// status line captured, and the path. Every block is optional and simply absent when its data is
/// — a desktop-app session has no totals, a directory outside git has no branch.
struct PanelSessionDetailView: View {
    let detail: PanelSessionDetail
    let pct: Int?
    let assumed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let pct {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Context").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Text(contextFigure(pct))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    PanelBar(value: Double(max(0, min(100, pct))) / 100,
                             fill: PanelTheme.level(Double(pct) / 100)
                                ?? Color(nsColor: .systemGreen))
                }
            }
            if let cost = detail.cost, let duration = detail.duration {
                HStack(alignment: .top, spacing: 0) {
                    detailCell("Cost", String(format: "$%.2f", cost))
                    detailCell("Duration", SessionFormat.elapsed(duration))
                    if let added = detail.linesAdded, let removed = detail.linesRemoved,
                       added + removed > 0 {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("LINES").font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.tertiary)
                            HStack(spacing: 4) {
                                Text("+\(added)").foregroundStyle(Color(nsColor: .systemGreen))
                                Text("−\(removed)").foregroundStyle(Color(nsColor: .systemRed))
                            }
                            .font(.system(size: 12).monospacedDigit())
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if let dirty = detail.dirty, dirty > 0 {
                Text("\(dirty) uncommitted \(dirty == 1 ? "file" : "files")")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .systemOrange))
            }
            if !detail.model.isEmpty || !detail.cwd.isEmpty {
                HStack(spacing: 6) {
                    if !detail.model.isEmpty {
                        Text(SessionFormat.prettyModel(detail.model))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.72))
                    }
                    if !detail.cwd.isEmpty {
                        Text(shortPath)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.72))
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func contextFigure(_ pct: Int) -> String {
        var figure = (assumed ? "~" : "") + "\(pct)%"
        if let tokens = detail.tokens, let window = detail.window {
            figure += " · \(SessionFormat.compact(tokens)) of \(SessionFormat.compact(window))"
        }
        return figure
    }

    private var shortPath: String { (detail.cwd as NSString).abbreviatingWithTildeInPath }

    private func detailCell(_ caption: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(caption.uppercased()).font(.system(size: 9, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(value).font(.system(size: 12).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - MCP

struct PanelMCPTab: View {
    @ObservedObject var store: PanelStore

    private var mcp: PanelMCP { store.snapshot.mcp }
    /// The waiting list expands like any other row, out of the same set: a second piece of state
    /// would need its own animation gate and its own reset on open, and would drift from both.
    private var showWaiting: Bool { store.expanded.contains(PanelStore.waitingAuthID) }

    var body: some View {
        VStack(spacing: 0) {
            PanelSectionTitle(text: mcp.summary) {
                Text(mcp.toolsLine)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                // The two rows that used to sit at the bottom of the menu, as the two glyphs they
                // always were: one re-checks, one opens the file every switch here writes to.
                Button { store.checkMCPNow() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(PanelButtonStyle(filled: false))
                .keyboardShortcut("r", modifiers: .command)
                .disabled(mcp.checking)
                .help(mcp.checking ? "Checking MCP…" : "Check MCP now (⌘R)")
                .accessibilityLabel("Check MCP now")
                Button { store.openSettingsJSON() } label: {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(PanelButtonStyle(filled: false))
                .help("Open settings.json — every server and tool switch is written there")
                .accessibilityLabel("Open settings.json")
            }

            if let change = mcp.change {
                Text("changed:  " + change)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(mcp.changeIsBad ? Color(nsColor: .systemRed)
                                                     : Color(nsColor: .systemBlue))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 5)
                    // Worth saying exactly once, next to the change that prompts the question.
                    .help("Applies to new sessions — an open one keeps the tools it started with")
            }

            if let refusal = mcp.refusal { refusalBlock(refusal) }

            if !mcp.groups.isEmpty {
                PanelCard {
                    VStack(spacing: 0) {
                        ForEach(Array(mcp.groups.enumerated()), id: \.element.id) { i, group in
                            PanelGroupCaption(title: group.title, divided: i > 0)
                            ForEach(Array(group.servers.enumerated()), id: \.element.id) { j, server in
                                // The stagger counts rows down the whole list, not per group: a
                                // group starting its own count over would land its first row on
                                // top of the previous group's last one.
                                PanelServerRow(server: server, store: store)
                                    .panelEntrance(mcp.rowsBefore(group: i) + j)
                            }
                        }
                    }
                    .padding(.bottom, 4)
                }
            }

            if !mcp.waitingAuth.isEmpty { waitingBlock }
            if let error = mcp.error { errorBlock(error) }
        }
    }

    private var waitingBlock: some View {
        VStack(spacing: 0) {
            Button { store.toggleExpanded(PanelStore.waitingAuthID) } label: {
                HStack(spacing: 6) {
                    Text("\(mcp.waitingAuth.count) waiting for authorisation")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    PanelDisclosure(open: showWaiting)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Run /mcp in a terminal to authorise these")

            if showWaiting {
                PanelCard {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(mcp.waitingAuth, id: \.self) { name in
                            Text(name).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    /// Why the row that was just switched sprang back. Above the list, beside the "changed:" line
    /// that reports what a switch did do: the reason used to reach the system log and nothing
    /// else, which left a switch that moved, spun and moved back looking like a broken button.
    private func refusalBlock(_ refusal: SwitchRefusal) -> some View {
        let config = (Provider.named(refusal.provider).configFile(home: "") as NSString).lastPathComponent
        return VStack(alignment: .leading, spacing: 7) {
            Text("Switch not applied: " + refusal.reason)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true)
            Button("Open " + config) { store.openConfig(of: refusal.provider) }
                .buttonStyle(PanelButtonStyle())
                .help("The file this switch writes to")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
    }

    private func errorBlock(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Check failed: " + error)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true)
            // EPERM against a session's folder is macOS's network-volume permission in practice:
            // FUSE mounts (arc, sshfs) count as network volumes, the dialog is shown once, and a
            // declined one is never asked again by the system — the checks then fail forever with
            // nothing saying why or what to do.
            if store.snapshot.mcp.errorIsPermission {
                Button("Grant access to network volumes…") { store.openFilesPrivacySettings() }
                    .buttonStyle(PanelButtonStyle())
                    .help("A session lives on a volume this app was denied access to. Enable this"
                          + " app under Files & Folders in System Settings — network and FUSE"
                          + " mounts sit under Network Volumes, external drives under Removable"
                          + " Volumes, both in that pane.")
                // The second way out, and on some machines the only one: macOS shows the
                // network-volume dialog once, ever, and a declined one is never offered again by
                // the system. Resetting that decision is what makes it ask on the next check.
                PanelCopyButton(copy: store.copyResetCommand) { copied in
                    Text(copied ? "Copied. Paste it in Terminal" : "Copy the command that makes macOS ask again")
                }
                .buttonStyle(PanelButtonStyle())
                .help(store.resetCommand)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 9)
        .padding(.horizontal, 4)
    }
}

struct PanelGroupCaption: View {
    let title: String
    let divided: Bool

    var body: some View {
        VStack(spacing: 0) {
            if divided { PanelHairline().padding(.top, 5) }
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .medium))
                .kerning(0.4)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 2)
        }
    }
}

struct PanelServerRow: View {
    let server: PanelServer
    @ObservedObject var store: PanelStore

    private var open: Bool { store.expanded.contains(server.id) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                marker
                Text(server.name)
                    .font(.system(size: 13))
                    .foregroundStyle(server.enabled ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(server.tail)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(server.state == "failed" ? Color(nsColor: .systemRed)
                                                              : Color.secondary)
                if !server.tools.isEmpty {
                    Button { store.toggleExpanded(server.id) } label: {
                        PanelDisclosure(open: open)
                            .frame(width: 20, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(open ? "Hide tools" : "Show tools")
                }
                Toggle(server.name, isOn: Binding(
                    get: { server.enabled },
                    set: { store.setServer(server, enabled: $0) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .help(server.tip)

            if open {
                VStack(spacing: 0) {
                    Text("Click a switch to keep a tool out of \(Provider.named(server.provider).title)'s context")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.top, 3)
                        .padding(.bottom, 4)
                    ForEach(server.tools) { tool in
                        PanelToolRow(tool: tool, server: server, store: store)
                    }
                }
                .padding(.bottom, 5)
            }
        }
    }

    @ViewBuilder
    private var marker: some View {
        // "pending" alone would not justify a spinner: a server can sit pending for reasons no
        // check will resolve — an authorisation nobody has granted — and an arc turning next to
        // work nobody is doing claims progress that is not happening.
        if server.checking {
            PanelSpinner()
        } else {
            Circle().fill(PanelTheme.serverTint(server.state)).frame(width: 7, height: 7)
                .animation(Motion.enabled ? Motion.easeOut(0.2) : nil, value: server.state)
        }
    }
}

struct PanelToolRow: View {
    let tool: PanelTool
    let server: PanelServer
    /// A plain reference, not @ObservedObject: the row reads nothing published, and with a
    /// hundred-tool server expanded the subscription rebuilt a hundred bodies on every publish.
    let store: PanelStore

    var body: some View {
        HStack(spacing: 8) {
            Text(tool.name)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(tool.enabled ? Color.secondary : Color.secondary.opacity(0.55))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Toggle(tool.name, isOn: Binding(
                get: { tool.enabled },
                set: { store.setTool(server: server, tool: tool.name, enabled: $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.leading, 22)
        .padding(.trailing, 10)
        .padding(.vertical, 2)
        .help(tool.help)
    }
}

/// The divider between rows inside a card — thinner and quieter than a Divider().
struct PanelHairline: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(PanelTheme.cardBorder(scheme))
            .frame(height: 0.7)
    }
}
