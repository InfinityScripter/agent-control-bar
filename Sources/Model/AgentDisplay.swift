import Foundation

/// The effective subscription selection for the current menu bar and panel.
struct AgentDisplay: Equatable {
    let hiddenServices: Set<ModelService>
    var iconOnly = false

    var panelProviders: Set<String> {
        Set((Provider.sessionProviders + Provider.limitsOnly)
            .filter { !hiddenServices.contains(.native(for: $0.id)) }.map(\.id))
    }

    /// Only session agents have a menu-bar slot: a limits-only agent there would be an empty slot,
    /// and would keep the working-count ring from reading "nothing shown" as icon only.
    var barProviders: Set<String> {
        iconOnly ? [] : panelProviders.intersection(Provider.sessionProviders.map(\.id))
    }

    func inBar(_ provider: String) -> Bool { barProviders.contains(provider) }
    func inPanel(_ provider: String) -> Bool { panelProviders.contains(provider) }

    func limits(claude: LimitsSet?, codex: LimitsSet?, antigravity: LimitsSet? = nil, cursor: LimitsSet? = nil,
                grok: LimitsSet? = nil, opencode: LimitsSet? = nil, forBar: Bool) -> LimitsBoard {
        let shows = forBar ? barProviders : panelProviders
        return LimitsBoard(claude: shows.contains(Provider.claude.id) ? claude : nil,
                           codex: shows.contains(Provider.codex.id) ? codex : nil,
                           antigravity: shows.contains(Provider.antigravity.id) ? antigravity : nil,
                           cursor: shows.contains(Provider.cursor.id) ? cursor : nil,
                           grok: shows.contains(Provider.grok.id) ? grok : nil,
                           opencode: shows.contains(Provider.opencode.id) ? opencode : nil)
    }
}

enum MenuBarAppearance: String {
    case agentIcons, workingCount, iconOnly

    init(defaults: UserDefaults) {
        if let raw = defaults.string(forKey: "menuBarAppearance"), let saved = Self(rawValue: raw) {
            self = saved
        } else if defaults.string(forKey: "agentDisplay") == "hidden" {
            self = .iconOnly
        } else {
            self = defaults.bool(forKey: "showWorkingCount") ? .workingCount : .agentIcons
        }
    }
}

/// Which subscriptions the user wants shown, kept per service in three states: explicitly hidden,
/// explicitly shown, or automatic.
///
/// A saved choice speaks only for the agents it could name when it was made; every other agent
/// follows detection until the user flips that agent's own switch; explicit flips are stored per
/// service and never overwritten by detection.
///
/// An old "Both" cannot tell a pick made before Cursor existed, when Both meant every agent the app
/// knew, from 0.31.0's "Claude Code and Codex". It is read as the first; a 0.31.0 user who meant to
/// leave Cursor out hides it with Cursor's own switch.
struct SubscriptionSelection {
    private(set) var hidden: Set<ModelService>
    private(set) var shown: Set<ModelService> = []

    /// Agents that may be missing from this Mac and so follow detection, Claude among them
    /// (ClaudePresence); a provider added later joins without another migration.
    static var agents: Set<ModelService> {
        Set((Provider.sessionProviders + Provider.limitsOnly).map { ModelService.native(for: $0.id) })
    }

    init(defaults: UserDefaults) {
        if let saved = defaults.stringArray(forKey: "hiddenSubscriptions") {
            hidden = Self.services(saved)
            shown = Self.services(defaults.stringArray(forKey: "shownSubscriptions") ?? []).subtracting(hidden)
            return
        }
        hidden = Self.services(defaults.stringArray(forKey: "hiddenModelServices") ?? [])
        // The old agent picker speaks only for Claude and Codex (and Cursor where it names it);
        // see the type's comment for why "both" leaves Cursor to detection.
        switch defaults.string(forKey: "agentDisplay") {
        case "claude":
            hidden.insert(.openai)
            shown = [.anthropic]
        case "codex":
            hidden.insert(.anthropic)
            shown = [.openai]
        case "both", "hidden":
            shown = [.anthropic, .openai]
        case "all":
            shown = [.anthropic, .openai, .cursor]
        case "cursor":
            // Spelled out rather than "every case but Cursor": a service added later was never
            // offered to this pick and must not be hidden by it forever.
            hidden.formUnion([.anthropic, .openai, .deepseek, .zai, .openrouter, .custom])
            shown = [.cursor]
        default:
            break
        }
        // An old per-service switch is more specific than the agent picker.
        shown.subtract(hidden)
    }

    private static func services(_ raw: [String]) -> Set<ModelService> {
        Set(raw.compactMap(ModelService.init(rawValue:)))
    }

    /// `available` runs several times per tick for every automatic agent, so it must stay cheap:
    /// memory, or at most a stat of a few fixed paths.
    func display(available: (ModelService) -> Bool, iconOnly: Bool) -> AgentDisplay {
        let undetected = Self.agents.subtracting(hidden).subtracting(shown).filter { !available($0) }
        return AgentDisplay(hiddenServices: hidden.union(undetected), iconOnly: iconOnly)
    }

    /// Records only the flipped service: copying what detection decided right now would turn
    /// "not found on this Mac yet" into a permanent hide.
    mutating func set(_ service: ModelService, visible: Bool, defaults: UserDefaults) {
        if visible {
            hidden.remove(service)
            shown.insert(service)
        } else {
            hidden.insert(service)
            shown.remove(service)
        }
        save(defaults)
    }

    /// Turning on one of an agent's sources is a later decision than an old hide, so the agent goes
    /// back to detection. Not to an explicit show: turning the source off again should hide it.
    mutating func clearHide(_ service: ModelService, defaults: UserDefaults) {
        guard hidden.remove(service) != nil else { return }
        save(defaults)
    }

    private func save(_ defaults: UserDefaults) {
        defaults.set(hidden.map(\.rawValue).sorted(), forKey: "hiddenSubscriptions")
        defaults.set(shown.map(\.rawValue).sorted(), forKey: "shownSubscriptions")
    }
}
