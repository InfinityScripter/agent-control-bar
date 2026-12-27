import SwiftUI

struct PanelCodexHistory: View {
    @ObservedObject var store: PanelStore
    private struct Controls {
        var query = ""
        var visibleCount = 8
        var copiedID: String?
        var actionError: String?
    }
    private let _controls = State(initialValue: Controls())
    private var controls: Controls {
        get { _controls.wrappedValue }
        nonmutating set { _controls.wrappedValue = newValue }
    }

    var body: some View {
        VStack(spacing: 7) {
            PanelHistorySearchField(prompt: "Search Codex history", refreshLabel: "Refresh Codex history",
                                    query: _controls.projectedValue.query,
                                    refreshing: store.snapshot.codexHistory == .loading, refresh: refresh)
                .onChange(of: controls.query) { _ in controls.visibleCount = 8 }
            if let actionError = controls.actionError {
                PanelHistoryMessage(text: actionError)
            }
            switch store.snapshot.codexHistory {
            case .idle, .loading:
                PanelHistoryLoading(text: "Loading Codex history…")
            case .failed(let upgradeRequired):
                PanelHistoryMessage(text: upgradeRequired
                                    ? "Update to a stable Codex version 0.168 or later to browse its history."
                                    : "Couldn't load Codex history. Use Refresh to try again.")
            case .loaded(let history, let canOpenInCodex):
                results(history, canOpenInCodex: canOpenInCodex)
            }
        }
        .padding(.top, PanelTheme.itemGap)
        .onAppear(perform: refresh)
    }

    @ViewBuilder
    private func results(_ history: CodexHistory, canOpenInCodex: Bool) -> some View {
        let shownLive = Set(store.snapshot.sessions.lazy.filter { $0.provider == Provider.codex.id }.map(\.sessionID))
        let matches = history.matching(controls.query, excluding: shownLive, hiding: store.snapshot.hiddenModelServices)
        let visibleCount = controls.visibleCount
        if matches.isEmpty {
            PanelHistoryMessage(text: controls.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "No recent Codex chats match the current view."
                                : "No matches in recent Codex chats.")
        } else {
            PanelCard {
                VStack(spacing: 0) {
                    ForEach(Array(matches.prefix(visibleCount).enumerated()), id: \.element.id) { index, thread in
                        if index > 0 { PanelHairline() }
                        historyRow(thread, history: history, canOpenInCodex: canOpenInCodex)
                    }
                }
            }
            if matches.count > visibleCount {
                Button("Show more (\(matches.count - visibleCount))") { controls.visibleCount += 8 }
                    .buttonStyle(PanelButtonStyle())
            }
        }
        if history.hasMore {
            PanelHistoryPageNote(count: history.threads.count)
        }
    }

    private func historyRow(_ thread: CodexHistory.Thread, history: CodexHistory,
                            canOpenInCodex: Bool) -> some View {
        let live = store.snapshot.liveCodexIDs.contains(thread.id)
        let openLabel = live ? "Focus live session" : "Open in ChatGPT"
        return HStack(spacing: PanelTheme.itemGap) {
            Image(systemName: "bubble.left")
                .font(PanelTheme.detail)
                .foregroundStyle(PanelTheme.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PanelTheme.tight) {
                Text(thread.title)
                    .font(PanelTheme.body.weight(.medium))
                    .lineLimit(2)
                subtitle(thread, live: live)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([thread.title, thread.cwd, thread.branch].filter { !$0.isEmpty }.joined(separator: "\n"))
            if live || (canOpenInCodex && thread.threadURL != nil) {
                Button {
                    controls.actionError = nil
                    store.openCodexHistoryThread(thread) { opened in
                        if !opened { controls.actionError = "Couldn't open this chat. Refresh and try again." }
                    }
                } label: { Image(systemName: "arrow.up.right") }
                    .buttonStyle(PanelButtonStyle())
                    .help(openLabel)
                    .accessibilityLabel("\(openLabel): \(thread.title)")
            }
            if !live, thread.resumeCommand(codexHome: history.codexHome) != nil {
                let copied = controls.copiedID == thread.id
                Button {
                    controls.actionError = nil
                    controls.copiedID = store.copyCodexResumeCommand(thread) ? thread.id : nil
                    if controls.copiedID == nil {
                        controls.actionError = "Couldn't copy the command. Refresh and try again."
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "terminal")
                }
                .buttonStyle(PanelButtonStyle())
                .help(copied ? "Resume command copied" : "Copy resume command")
                .accessibilityLabel(copied ? "Resume command copied" : "Copy resume command for \(thread.title)")
            }
        }
        .padding(.horizontal, PanelTheme.pad)
        .padding(.vertical, 7)
    }

    private func subtitle(_ thread: CodexHistory.Thread, live: Bool) -> some View {
        let updated = Date(timeIntervalSince1970: thread.updatedAt)
        let source = thread.service == .openai ? "" : thread.sourceLabel
        let detail = [live ? "Live" : "", thread.workspace, thread.branch, source]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let tag = thread.service == .openai ? thread.sourceLabel : thread.service.title
        return PanelHistorySubtitle(detail: detail, date: SessionFormat.touched(updated), tag: tag)
    }

    private func refresh() {
        controls.actionError = nil
        controls.copiedID = nil
        store.refreshCodexHistory()
    }
}
