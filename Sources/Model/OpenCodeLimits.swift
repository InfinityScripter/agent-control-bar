import Foundation

/// The rules for OpenCode Go's limits that are not about the file: where OpenCode keeps its data,
/// what each outcome scripts/mcpbar_opencode.py writes is called, and when the timer may skip a
/// check. The check sends OpenCode's stored key to opencode.ai, so it keeps agy's pace
/// (AntigravityLimits) rather than Codex's minute.
enum OpenCodeLimits {
    /// The folder mcpbar_opencode.py reads auth.json and opencode.db from. XDG_DATA_HOME counts only
    /// as an absolute path, the script's rule: a relative one would mean a different folder for
    /// every working directory. The app passes its own environment to the script unchanged, so both
    /// sides see the same variable.
    static func dataDir(home: String, environment: [String: String]) -> String {
        let xdg = environment["XDG_DATA_HOME"] ?? ""
        return (xdg.hasPrefix("/") ? xdg : home + "/.local/share") + "/opencode"
    }

    /// Either file is somewhere a key may be; with neither, the check could only answer no_key.
    static func installed(dataDir: String, exists: (String) -> Bool) -> Bool {
        exists(dataDir + "/auth.json") || exists(dataDir + "/opencode.db")
    }

    /// What the panel and Settings call each outcome. Nothing here is calm: every failure is one
    /// the next check can clear. `empty` (no key, no Go subscription) reaches only Settings — the
    /// panel and the Usage window hide an empty OpenCode Go (LimitsStatus.hides). A category this
    /// build does not know reads as a plain failure.
    static func words(state: String, detail: String) -> (title: String, hint: String, calm: Bool) {
        let retry = "Next check in 15 min."
        if state == "empty" {
            return detail == "no_subscription"
                ? ("This OpenCode account has no Go subscription", "There are no Go limits to show.", true)
                : ("No OpenCode Go key on this Mac", "Sign in to OpenCode Go in OpenCode.", true)
        }
        switch detail {
        case "not_signed_in":
            return ("OpenCode Go did not accept the stored key", "Sign in again in OpenCode. " + retry, false)
        case "timeout":
            return ("OpenCode Go limits check timed out", retry, false)
        case "network":
            return ("Could not reach opencode.ai", "Check your connection. " + retry, false)
        case "invalid_reply":
            return ("OpenCode Go's limits reply can't be read", "The service may have changed. " + retry, false)
        case "http_error":
            return ("OpenCode Go's usage service failed", retry, false)
        case "key_unreadable":
            return ("Can't read OpenCode's stored key", "Its key files could not be read. " + retry, false)
        default:
            return ("OpenCode Go limits check failed", retry, false)
        }
    }

    /// Only the empty states have a one-line reason, and an empty OpenCode Go is never drawn; the
    /// table exists so the panel's rule can treat every provider alike.
    static func calmReason(state: String, detail: String) -> String? {
        state == "empty" ? (detail == "no_subscription" ? "No Go subscription" : "No key on this Mac") : nil
    }

    static func emptyStripText(enabled: Bool, installed: Bool) -> String {
        guard enabled else { return "OpenCode Go limits are switched off in Settings" }
        return installed ? "No OpenCode Go limit data yet" : "OpenCode was not found on this Mac"
    }

    /// Whether the timer should skip this check: the last one found no key or no subscription less
    /// than six hours ago. Otherwise a Mac with OpenCode but no Go plan would send its key to
    /// opencode.ai 96 times a day for a provider nobody sees. Opening the panel still asks.
    static func scheduledWaits(after status: LimitsStatus?, now: Double) -> Bool {
        guard let status, status.state == "empty" else { return false }
        return (0..<AntigravityLimits.settledRecheck).contains(now - status.ts)
    }
}
