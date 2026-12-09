/// The model endpoint used by a session, independently of the agent that hosts it.
enum ModelService: String, CaseIterable, Identifiable {
    case anthropic, openai, cursor, antigravity, deepseek, zai, openrouter, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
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
        default: return .anthropic
        }
    }

    init(reported: String?, agent: String) {
        guard let reported, !reported.isEmpty else {
            self = Self.native(for: agent)
            return
        }
        self = Self(rawValue: reported) ?? .custom
    }
}
