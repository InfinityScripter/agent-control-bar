import Foundation

/// The effective subscription selection for the current menu bar and panel.
struct AgentDisplay: Equatable {
    let hiddenServices: Set<ModelService>
    var iconOnly = false

    var panelProviders: Set<String> {
        Set(Provider.sessionProviders.filter { !hiddenServices.contains(.native(for: $0.id)) }.map(\.id))
    }

    var barProviders: Set<String> { iconOnly ? [] : panelProviders }

    func inBar(_ provider: String) -> Bool { !iconOnly && inPanel(provider) }
    func inPanel(_ provider: String) -> Bool { panelProviders.contains(provider) }

    func limits(claude: LimitsSet?, codex: LimitsSet?, forBar: Bool) -> LimitsBoard {
        let shows = forBar ? barProviders : panelProviders
        return LimitsBoard(claude: shows.contains(Provider.claude.id) ? claude : nil,
                           codex: shows.contains(Provider.codex.id) ? codex : nil)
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

struct SubscriptionSelection {
    private(set) var hidden: Set<ModelService>
    private var detectsAgents = false

    init(defaults: UserDefaults) {
        if let saved = defaults.stringArray(forKey: "hiddenSubscriptions") {
            hidden = Set(saved.compactMap(ModelService.init(rawValue:)))
            return
        }
        hidden = Set((defaults.stringArray(forKey: "hiddenModelServices") ?? []).compactMap(ModelService.init(rawValue:)))
        // Combine the old agent picker and model-service switches on upgrade.
        switch defaults.string(forKey: "agentDisplay") {
        case "claude": hidden.formUnion([.openai, .cursor])
        case "codex": hidden.formUnion([.anthropic, .cursor])
        case "cursor": hidden.formUnion(ModelService.allCases.filter { $0 != .cursor })
        case "both": hidden.insert(.cursor)
        case "all", "hidden": break
        default: detectsAgents = true
        }
    }

    func display(codexInstalled: @autoclosure () -> Bool, cursorAvailable: @autoclosure () -> Bool,
                 iconOnly: Bool) -> AgentDisplay {
        var excluded = hidden
        if detectsAgents {
            if !cursorAvailable() { excluded.insert(.cursor) }
            if !codexInstalled() { excluded.insert(.openai) }
        }
        return AgentDisplay(hiddenServices: excluded, iconOnly: iconOnly)
    }

    mutating func set(_ service: ModelService, visible: Bool, in display: AgentDisplay, defaults: UserDefaults) {
        hidden = display.hiddenServices
        if visible { hidden.remove(service) }
        else { hidden.insert(service) }
        detectsAgents = false
        defaults.set(hidden.map(\.rawValue).sorted(), forKey: "hiddenSubscriptions")
    }
}
