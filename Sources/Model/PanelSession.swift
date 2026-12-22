import Foundation

struct PanelSession: Equatable, Identifiable {
    /// "<provider>:<id>" — unique across agents, which is what a list identity has to be.
    let id: String
    /// The agent's own session id, which is what its own app answers to on a click.
    let sessionID: String
    let version: String
    let provider: String
    let name: String
    let branch: String
    /// "Thinking…", "Working…", "Needs you", or "Idle" — the row's own words for its state.
    let status: String
    let eff: String
    let asyncQuestion: Bool
    /// When the turn started, present only while the session is working. The row draws its clock
    /// from this once a second; a finished "43s" would change the whole snapshot every second,
    /// and at the pace of the 0.4 s poll, so the seconds came out uneven.
    let startedAt: Double?
    let pct: Int?
    let assumed: Bool
    let tag: String
    /// Whether a click has a window to bring forward (SessionFormat.canOpen). Where exactly it
    /// lands is the controller's to work out from the session itself, by this row's `id`.
    let canOpen: Bool
    let threadURL: URL?
    let resumeCommand: String?
    let detail: PanelSessionDetail
    var modelService: ModelService? = nil

    var working: Bool { isWorkingState(eff) }
    var activityGroup: SessionActivityGroup { SessionActivityGroup(state: eff, asyncQuestion: asyncQuestion) }
    var serviceLabel: String? {
        guard let modelService, modelService != .native(for: provider) else { return nil }
        return modelService.title
    }
    var questionLabel: String? { asyncQuestion && eff != "permission" ? "Question" : nil }

    /// The row draws activity and Question separately; diagnostics combine those same values.
    var subtitle: String {
        [activityText, questionLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var activityText: String {
        [branch, progressText()].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What the session is doing and for how long: the half of the line a row keeps whole.
    func progressText(at now: Date = Date()) -> String {
        [status, startedAt.map { SessionFormat.clock(since: $0, now: now.timeIntervalSince1970) } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// What the row cannot carry, shown when the row is expanded: the same blocks the hover card drew.
struct PanelSessionDetail: Equatable {
    var model = ""
    var dirty: Int?
    var tokens: Int?
    var window: Int?
    var cost: Double?
    var duration: Int?
    var linesAdded: Int?
    var linesRemoved: Int?
    var cwd = ""
}

/// Live only searches rows the user can already see. History and hidden services stay out.
struct LiveSessionSearch {
    let rows: [PanelSession]
    let hiddenAttention: Int
    let target: PanelSession?

    init(_ sessions: [PanelSession], query: String) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            rows = sessions
            hiddenAttention = 0
            target = nil
            return
        }
        rows = sessions.filter { row in
            HistorySearch.matches(query, in: [
                row.name, row.branch, row.detail.cwd, row.sessionID,
                row.detail.model, SessionFormat.prettyModel(row.detail.model),
                Provider.named(row.provider).title, row.modelService?.selectionTitle ?? "",
                row.tag, row.activityGroup.rawValue, row.status, row.questionLabel ?? ""
            ])
        }
        hiddenAttention = sessions.filter { $0.activityGroup == .needsYou }.count
            - rows.filter { $0.activityGroup == .needsYou }.count
        target = Self.singleTarget(rows)
    }

    static func attentionTarget(in sessions: [PanelSession]) -> PanelSession? {
        singleTarget(sessions.filter { $0.activityGroup == .needsYou })
    }

    // Count all matches first. A second row with no window still makes the choice ambiguous.
    private static func singleTarget(_ rows: [PanelSession]) -> PanelSession? {
        guard rows.count == 1, let row = rows.first, row.canOpen else { return nil }
        return row
    }
}
