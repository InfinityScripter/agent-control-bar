import SwiftUI

// The two tabs. Sessions is what you look at, MCP is what you change — which is why they are two
// tabs at all: the list of servers is long enough that scrolling past it to check a session is
// the thing the old single menu got wrong.

// MARK: - Sessions

struct PanelSessionsTab: View {
    @ObservedObject var store: PanelStore
    private enum Shown { case live, claude, codex }
    private let shown = State(initialValue: Shown.live)

    var body: some View {
        let snapshot = store.snapshot
        VStack(spacing: 0) {
            if snapshot.offersClaudeHistory || snapshot.offersCodexHistory {
                Picker("Session view", selection: selection) {
                    Text("Live").tag(Shown.live)
                    if snapshot.offersClaudeHistory { Text("Claude").tag(Shown.claude) }
                    if snapshot.offersCodexHistory { Text("Codex").tag(Shown.codex) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.top, 8)
            }
            switch selection.wrappedValue {
            case .claude: PanelClaudeHistory(store: store)
            case .codex: PanelCodexHistory(store: store)
            case .live: liveSessions
            }
        }
    }

    /// The chosen view, or Live once Settings stops offering the chosen history — so the picker
    /// never points at a segment it no longer draws.
    private var selection: Binding<Shown> {
        Binding(get: {
            switch shown.wrappedValue {
            case .claude where !store.snapshot.offersClaudeHistory: return .live
            case .codex where !store.snapshot.offersCodexHistory: return .live
            default: return shown.wrappedValue
            }
        }, set: { shown.wrappedValue = $0 })
    }

    private var liveSessions: some View {
        VStack(spacing: 0) {
            // Above the list, not below it: it explains what the list is missing, and an empty tab
            // is short enough that a line under "No session running" reads as an afterthought.
            if let hooks = store.snapshot.hooks { hooksBlock(hooks) }
            if let error = store.snapshot.sessionDismissalError {
                PanelNotice(glyph: "exclamationmark.triangle", text: error)
                    .padding(.bottom, 8)
            }
            if store.snapshot.sessions.isEmpty {
                emptyState
            } else {
                ForEach(SessionActivityGroup.allCases, id: \.self) { group in
                    let rows = store.snapshot.sessions.filter { $0.activityGroup == group }
                    if !rows.isEmpty {
                        sessionGroup(group, rows: rows)
                    }
                }
            }
            if store.snapshot.codexHooksBlocked { codexHooksBlock }
        }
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
                        PanelSessionRow(session: session, store: store).panelEntrance(i)
                    }
                }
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
                Button("What gets approved") { store.revealCodexHooks() }
                    .buttonStyle(PanelButtonStyle())
                    .help("Opens ~/.codex/hooks.json in the Finder — the exact file Codex is "
                          + "asking about. Every entry runs one script this app installed, and "
                          + "that script writes one small file per session and reads nothing else.")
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
        let head: String = "Codex skips any hook it has not been told to trust, and \(n) of this "
            + "app's are still waiting — so it writes down no session at all.\n"
        let tail: String = "Approve has Codex record the same approval its own review screen "
            + "would, for these entries only. Read them first with What gets approved."
        return head + tail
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
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            Button(hooks.checking ? "Checking…" : "Try again") { store.checkHooks() }
                .buttonStyle(PanelButtonStyle())
                .disabled(hooks.checking)
                .help("Installs the hooks again and checks that the node they call starts")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(store.snapshot.offerOpenClaude ? "No session running" : "Nothing running")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            // No live session to pin, but the desktop app is up — give a way back in.
            if store.snapshot.offerOpenClaude {
                Button("Open Claude") { store.openClaude() }
                    .buttonStyle(PanelButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

struct PanelSessionRow: View {
    let session: PanelSession
    @ObservedObject var store: PanelStore

    @Environment(\.colorScheme) private var scheme
    private var isCursor: Bool { session.provider == Provider.cursor.id }

    private var open: Bool { store.expanded.contains(session.id) }

    /// The dot's colour is the state: the app's own amber when the session is waiting on YOU —
    /// the same hue the menu bar badge uses, so one colour means one thing — and a quiet grey once
    /// it is resting. A working session draws a spinner instead of a dot.
    private var tint: Color {
        session.eff == "permission" ? Color(nsColor: StatusController.amber)
                                    : .secondary.opacity(0.45)
    }

    /// The name is cut in the middle at this width ("tef-trigg…-frontend"), so the hover carries
    /// it whole, with the folder that tells two worktrees of one project apart.
    private var rowHelp: String {
        let action = session.questionLabel != nil ? Session.asyncQuestionHint
            : session.canOpen ? "Bring this session’s app to the front"
            : "No window recorded for this session"
        let path = (session.detail.cwd as NSString).abbreviatingWithTildeInPath
        return [session.name, path, action].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { store.openSession(session) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        marker
                        // The figure and the badge sit beside the NAME, not beside the pair of
                        // lines. Centred across both they took their width out of the subtitle
                        // too, and the clock at the end of it was the first thing to go:
                        // "main · Running command…" with no elapsed time at all.
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                // Claude rows keep the original uncluttered label. Other agents get a
                                // compact glyph so the project and surface can still fit on this line.
                                if session.provider == Provider.codex.id {
                                    let provider = Provider.named(session.provider)
                                    Image(systemName: provider.glyph)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .help(provider.title + " session")
                                }
                                Text(session.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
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
                                if isCursor {
                                    Text(session.tag.isEmpty ? "Cursor" : "Cursor · " + session.tag)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.primary.opacity(0.78))
                                        .fixedSize()
                                } else if !session.tag.isEmpty {
                                    PanelTag(text: session.tag).fixedSize()
                                }
                            }
                            HStack(spacing: 5) {
                                // Two texts, not `activityText` in one. In one, a long branch cut
                                // the line from its end: "codex/release-0.28.0 · Running co…",
                                // and the status and the clock are what the line is read for. So
                                // the branch gives way, from its middle, and they keep their
                                // width. By priority rather than a fixed size: the status word
                                // is the hook's label or one of the thinking words, and a long
                                // one held rigid would push the service tag off the row. Digits
                                // of one width, or the clock would move the branch's cut every
                                // second; it still moves when the clock gains a digit.
                                HStack(spacing: 0) {
                                    if !session.branch.isEmpty {
                                        Text(session.branch).truncationMode(.middle)
                                        if isCursor { Spacer(minLength: 6) }
                                        else { Text(" · ").layoutPriority(1) }
                                    }
                                    Text(session.progressText).monospacedDigit().layoutPriority(1)
                                }
                                .font(.system(size: 11, weight: session.eff == "permission" ? .semibold : .regular))
                                .foregroundStyle(session.eff == "permission" ? Color.primary : Color.primary.opacity(0.78))
                                .lineLimit(1)
                                if let service = session.serviceLabel {
                                    PanelTag(text: service).fixedSize()
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(rowHelp)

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

            if open {
                PanelSessionDetailView(detail: session.detail, pct: session.pct, assumed: session.assumed)
                VStack(alignment: .leading, spacing: 5) {
                    if let command = session.cursorResumeCommand {
                        Button { store.copyToPasteboard(command) } label: {
                            Label("Copy resume command", systemImage: "doc.on.doc")
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(PanelButtonStyle())
                        .help("Copy the terminal command to resume this Cursor chat in its project")
                    }
                    Button { store.dismissSession(session) } label: {
                        Text("Remove from list")
                            .foregroundStyle(isCursor ? Color.primary.opacity(0.78) : .secondary)
                    }
                    .buttonStyle(PanelButtonStyle())
                    .accessibilityLabel("Remove \(session.name) from list")
                    Text("Hides this status until new activity. The chat and process stay open.")
                        .font(.system(size: 10))
                        .foregroundStyle(isCursor ? Color.primary.opacity(0.78) : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.bottom, 9)
            }
        }
        .background(session.eff == "permission"
            ? Color(nsColor: StatusController.amber).opacity(0.16) : .clear)
        .overlay(alignment: .leading) {
            if session.eff == "permission" {
                Rectangle().fill(Color(nsColor: StatusController.amber)).frame(width: 3)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel((isCursor ? "Cursor " + session.tag + ", " : "") + "\(session.name), \(session.subtitle)"
            + (session.pct.map { ", context \($0)%" } ?? ""))
    }

    /// What stands at the head of the row. A pet says more than the dot and the spinner together —
    /// it animates the session's own state, so a row that needs you and a row that is working look
    /// different at a glance rather than differing by the colour of a 7pt circle. The dot and the
    /// spinner stay as the fallback for when there is no pet to draw at all.
    /// Each variant places itself on the name's line: a 7pt dot needs lifting, a pet carries its
    /// own margin inside its cell. The row asks for "the marker" and does not learn how any of
    /// them is padded, or a third kind would add a third branch out here as well as in here.
    @ViewBuilder
    private var marker: some View {
        if isCursor {
            Group {
                switch session.activityGroup {
                case .working:
                    Circle()
                        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2.4, 2.6]))
                        .foregroundStyle(Color(nsColor: .systemBlue))
                        .frame(width: 11, height: 11)
                case .needsYou:
                    Image(systemName: "exclamationmark.shield")
                        .foregroundStyle(scheme == .dark ? tint : Color(red: 0.62, green: 0.31, blue: 0.03))
                case .idle:
                    Image(systemName: "circle")
                        .foregroundStyle(.primary.opacity(0.72))
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 14, height: 16)
            .accessibilityHidden(true)
        } else if let atlas = store.petAtlas(of: session.provider) {
            PetView(atlas: atlas, state: session.eff, provider: session.provider)
        } else if session.working {
            PanelSpinner().padding(.top, 4)
        } else {
            Circle().fill(tint).frame(width: 7, height: 7).padding(.top, 4)
        }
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
                Button("Copy the command that makes macOS ask again") {
                    store.copyResetCommand()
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
                    Text("Click a switch to keep a tool out of Claude's context")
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
