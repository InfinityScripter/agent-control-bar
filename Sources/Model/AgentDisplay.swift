/// Which agents the app shows: the one setting that decides whose sessions and limits reach the
/// menu bar icon, and whose rows, limits and servers the panel lists.
///
/// An enum and not a string like a session's provider, because this value is never written by a
/// hook: it is the user's pick, saved by this app and read back by it, so there is no second
/// language to keep in step with.
enum AgentDisplay: String, CaseIterable, Identifiable {
    case claude
    case codex
    case cursor
    case both
    case all
    /// The menu bar keeps only its icon: no status, no timer, no limit bars. The panel still lists
    /// every agent — it is the only place left to look, and a click on the icon is a deliberate ask.
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .both: return "Claude Code and Codex"
        case .all: return "All agents"
        case .hidden: return "Hidden"
        }
    }

    /// Discover a new agent when no choice is saved. An explicit two-agent selection stays intact.
    static func resolve(saved: String?, codexInstalled: Bool, cursorAvailable: Bool = false) -> AgentDisplay {
        if let saved, let pick = AgentDisplay(rawValue: saved) { return pick }
        if cursorAvailable { return .all }
        return codexInstalled ? .both : .claude
    }

    /// The providers whose sessions and limits the menu bar icon reads.
    var barProviders: Set<String> {
        switch self {
        case .claude: return [Provider.claude.id]
        case .codex: return [Provider.codex.id]
        case .cursor: return [Provider.cursor.id]
        case .all: return Set(Provider.sessionProviders.map(\.id))
        case .both: return Set(Provider.all.map(\.id))
        case .hidden: return []
        }
    }

    /// The providers the panel lists. Hidden is about the menu bar only; see the case above.
    var panelProviders: Set<String> {
        self == .hidden ? Set(Provider.sessionProviders.map(\.id)) : barProviders
    }

    func inBar(_ provider: String) -> Bool { barProviders.contains(provider) }
    func inPanel(_ provider: String) -> Bool { panelProviders.contains(provider) }

    /// Both limit sets, with the ones this pick leaves out taken away, so the rules in LimitsBoard
    /// — which bars the icon draws, which groups the strip lists — see only what may be shown.
    func limits(claude: LimitsSet?, codex: LimitsSet?, forBar: Bool,
                hiding hiddenServices: Set<ModelService> = []) -> LimitsBoard {
        let shows = forBar ? barProviders : panelProviders
        return LimitsBoard(claude: shows.contains(Provider.claude.id) && !hiddenServices.contains(.anthropic) ? claude : nil,
                           codex: shows.contains(Provider.codex.id) && !hiddenServices.contains(.openai) ? codex : nil)
    }
}
