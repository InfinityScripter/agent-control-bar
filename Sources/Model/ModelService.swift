/// The model endpoint used by a session, independently of the agent that hosts it.
enum ModelService: String, CaseIterable, Identifiable {
    case anthropic, openai, cursor, antigravity, grok, opencode, deepseek, zai, openrouter, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        case .grok: return "Grok"
        case .opencode: return "OpenCode Go"
        case .deepseek: return "DeepSeek"
        case .zai: return "Z.ai"
        case .openrouter: return "OpenRouter"
        case .custom: return "Other services"
        }
    }

    var selectionTitle: String {
        switch self {
        case .anthropic: return "Claude Code (Anthropic)"
        case .openai: return "Codex (OpenAI)"
        case .antigravity: return "Antigravity (Google)"
        case .grok: return "Grok (xAI)"
        default: return title
        }
    }

    var accountTitle: String {
        switch self {
        case .cursor: return "Cursor subscription"
        case .zai: return "Z.ai Personal Coding Plan"
        case .deepseek: return "DeepSeek balance"
        default: return title
        }
    }

    static func native(for agent: String) -> ModelService {
        switch agent {
        case Provider.codex.id: return .openai
        case Provider.cursor.id: return .cursor
        case Provider.antigravity.id: return .antigravity
        case Provider.grok.id: return .grok
        case Provider.opencode.id: return .opencode
        case Provider.claude.id: return .anthropic
        default: return .custom
        }
    }

    /// What a session runs on when its file names no other service. OpenCode the agent is not
    /// OpenCode Go the subscription: only the limits follow the Go key.
    static func ofSession(_ agent: String) -> ModelService {
        agent == Provider.opencode.id ? .custom : native(for: agent)
    }

    init(reported: String?, agent: String) {
        guard let reported, !reported.isEmpty else {
            self = Self.ofSession(agent)
            return
        }
        self = Self(rawValue: reported) ?? .custom
    }
}
