import Foundation

/// Whether this Mac has Claude at all. It is detected like every other agent, but a miss costs its
/// users more than a false find, so any one sign is enough.
enum ClaudePresence {
    /// Claude Code's config, its transcripts and where its own and Homebrew's installers put it.
    /// ~/.claude alone is not a sign: this app's installer creates it.
    static func codePaths(home: String) -> [String] {
        [home + "/.claude.json", home + "/.claude/projects", home + "/.claude/local/claude",
         home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    }

    static func desktopPaths(home: String) -> [String] {
        ["/Applications/Claude.app", home + "/Applications/Claude.app"]
    }

    /// Claude Code, on whichever service it runs: what its MCP servers can be asked about.
    static func codeFound(home: String, liveSession: Bool, exists: (String) -> Bool) -> Bool {
        liveSession || codePaths(home: home).contains(where: exists)
    }

    static func found(home: String, liveSession: Bool, desktopRunning: Bool, exists: (String) -> Bool) -> Bool {
        desktopRunning || codeFound(home: home, liveSession: liveSession, exists: exists)
            || desktopPaths(home: home).contains(where: exists)
    }
}
