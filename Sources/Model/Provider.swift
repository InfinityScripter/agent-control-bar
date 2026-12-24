import Foundation

/// The hook directory identifies the agent even when a session file predates the provider field.
struct Provider: Equatable {
    let id: String
    let title: String
    /// The SF Symbol the panel tells the agents apart by — in the limits strip and on session rows.
    let glyph: String
    private let stateDirPath: String
    private let configPath: String

    static let claude = Provider(id: "claude", title: "Claude", glyph: "sparkle",
                                 stateDirPath: ".claude/control-bar/state.d",
                                 configPath: ".claude/settings.json")
    /// Codex's sessions are written by the same two hooks with `--provider codex`, into a directory
    /// of their own: the Claude contract has its own reap rules, and a stray Codex file in state.d
    /// would be cleaned up by rules meant for somebody else.
    static let codex = Provider(id: "codex", title: "Codex",
                                glyph: "chevron.left.forwardslash.chevron.right",
                                stateDirPath: ".claude/control-bar/codex/state.d",
                                configPath: ".codex/config.toml")
    static let cursor = Provider(id: "cursor", title: "Cursor", glyph: "cursorarrow",
                                 stateDirPath: ".claude/control-bar/cursor/state.d",
                                 configPath: ".cursor/mcp.json")
    /// A balloon for antigravity: Gemini's four-pointed star would read as Claude's sparkle, and the
    /// symbol is in SF Symbols 4, so it draws on macOS 13, the oldest system the app is built for.
    static let antigravity = Provider(id: "antigravity", title: "Antigravity", glyph: "balloon",
                                      stateDirPath: ".claude/control-bar/antigravity/state.d",
                                      configPath: ".gemini/config/mcp_config.json")
    /// Grok and OpenCode Go only report limits: no hooks write their sessions, so their state and
    /// config paths are placeholders that nothing reads.
    static let grok = Provider(id: "grok", title: "Grok", glyph: "bolt",
                               stateDirPath: ".claude/control-bar/grok/state.d",
                               configPath: ".grok/config.toml")
    static let opencode = Provider(id: "opencode", title: "OpenCode Go", glyph: "terminal",
                                   stateDirPath: ".claude/control-bar/opencode/state.d",
                                   configPath: ".config/opencode/opencode.json")
    /// The one menu bar slot that the agents with names of their own share.
    static let other = Provider(id: "other", title: "Other agents", glyph: "puzzlepiece.extension",
                                stateDirPath: ".claude/control-bar/other/state.d", configPath: "")
    /// Providers with account, limits and MCP integrations.
    static let all = [claude, codex]
    static let sessionProviders = all + [cursor, antigravity]
    /// Agents the app shows only limits for. Kept out of sessionProviders, which the session files,
    /// the reap and the menu-bar slots iterate.
    static let limitsOnly = [grok, opencode]
    /// The order of the limits strip and the Usage window's Limits tab. Spelled out because
    /// sessionProviders puts Cursor before Antigravity, and the strip has always drawn Antigravity first.
    static let limitsOrder = [claude, codex, antigravity, cursor, grok, opencode]

    /// A file without a provider is Claude's: it was written before Codex existed. Any other name
    /// is an agent's own, with a neutral mark and the folder the hooks write it to.
    static func named(_ id: String) -> Provider {
        if let known = (sessionProviders + limitsOnly).first(where: { $0.id == id }) { return known }
        guard !id.isEmpty else { return claude }
        return Provider(id: id, title: id, glyph: "puzzlepiece.extension",
                        stateDirPath: ".claude/control-bar/\(id)/state.d", configPath: "")
    }

    /// What a session's row, its banner and the search call the agent: OpenCode's sessions are not
    /// its Go subscription.
    static func agentTitle(_ id: String) -> String { id == opencode.id ? "OpenCode" : named(id).title }

    /// Whether the id is an agent that reports under a name of its own. OpenCode is one: it is
    /// limits-only as OpenCode Go, and its sessions come in this way. The names hooks/update.js
    /// refuses stay out.
    static func isOther(_ id: String) -> Bool {
        !(sessionProviders + [grok]).contains { $0.id == id }
            && id.range(of: #"^[a-z0-9-]{1,32}\z"#, options: .regularExpression) != nil
    }

    /// Whether the provider's logo is a black mask drawn in the text colour. Antigravity's mark is
    /// coloured and Cursor and Codex draw their own way, so only these three are tinted.
    var templateLogo: Bool { [Provider.claude.id, Provider.grok.id, Provider.opencode.id].contains(id) }

    /// Where the hooks write this agent's session files.
    func stateDir(home: String) -> String { home + "/" + stateDirPath }

    /// The file where this agent's MCP servers are configured.
    func configFile(home: String) -> String { home + "/" + configPath }
}

/// A session file as listed on disk, before its mtime is read.
struct StateFileEntry: Equatable {
    /// "<provider>:<id>": the two agents mint their ids independently, and the dictionaries keyed
    /// by this must not be able to mix them up.
    let key: String
    let path: String
    let provider: String
    let id: String
}

extension Provider {
    /// The session files currently on disk, for every session provider and the `others` found by
    /// OtherAgents (ignores the .tmp files mid-write).
    /// `list` is a directory listing; a directory that cannot be read lists as empty.
    static func stateFiles(home: String, others: [String] = [],
                           list: (String) -> [String]) -> [StateFileEntry] {
        (sessionProviders + others.map(named)).flatMap { agent in
            let provider = agent.id, dir = agent.stateDir(home: home)
            return list(dir)
                .filter { $0.hasSuffix(".json") }
                .map { name in
                    let id = (name as NSString).deletingPathExtension
                    return StateFileEntry(key: provider + ":" + id,
                                          path: (dir as NSString).appendingPathComponent(name),
                                          provider: provider, id: id)
                }
        }
    }

    /// Any program can fill another agent's folder, so only its newest files are read.
    static func newest(_ files: [SessionBoard.File]) -> [SessionBoard.File] {
        guard files.contains(where: { isOther($0.provider) }) else { return files }
        var count: [String: Int] = [:]
        return files.sorted { $0.mtime > $1.mtime }.filter { file in
            guard isOther(file.provider) else { return true }
            count[file.provider, default: 0] += 1
            return count[file.provider, default: 0] <= 100
        }
    }

    /// Where a session's own file lives — the one place that turns a session back into a path, so
    /// the reap cannot delete out of the wrong agent's directory.
    static func statePath(provider: String, id: String, home: String) -> String {
        (named(provider).stateDir(home: home) as NSString).appendingPathComponent(id + ".json")
    }
}

/// The agents with names of their own that have session files. Looked for at most every five
/// seconds; the files of a found one are still listed on every tick.
struct OtherAgents {
    private(set) var ids: [String] = []
    private var lookedAt = -Double.infinity

    mutating func refresh(now: Double, home: String, list: (String) -> [String]) {
        guard abs(now - lookedAt) >= 5 else { return }
        lookedAt = now
        ids = Array(list(home + "/.claude/control-bar").filter { id in
            Provider.isOther(id)
                && list(Provider.named(id).stateDir(home: home)).contains { $0.hasSuffix(".json") }
        }.sorted().prefix(16))
    }
}
