import Foundation

/// The rules for Grok's limits that are not about the file: where grok is looked for, what each
/// outcome scripts/mcpbar_grok.py writes is called, and when the timer may skip a check. The check
/// starts grok whole, like Antigravity's agy, so it shares agy's pace (AntigravityLimits).
enum GrokLimits {
    /// The places mcpbar_grok.py's GROK_CANDIDATES lists, in its order. The script also tries PATH,
    /// which a GUI app's stripped environment would not have: a grok found only there counts as not
    /// installed here, and the app starts no check the script could answer.
    static func binaryCandidates(home: String) -> [String] {
        [home + "/.local/bin/grok", "/opt/homebrew/bin/grok", "/usr/local/bin/grok"]
    }

    static func installed(home: String, exists: (String) -> Bool) -> Bool {
        binaryCandidates(home: home).contains(where: exists)
    }

    /// What the panel and Settings call each outcome. Calm only for what the next check will not
    /// change (no grok, a grok too old to report usage). `empty` means this sign-in has no plan
    /// limit at all — its words reach only Settings, because the panel and the Usage window hide
    /// an empty Grok (LimitsStatus.hides). A category this build does not know reads as a plain
    /// failure, so a newer script cannot make the block go quiet.
    static func words(state: String, detail: String) -> (title: String, hint: String, calm: Bool) {
        let retry = "Next check in 15 min."
        if state == "empty" {
            switch detail {
            case "managed_by_team": return ("Grok usage is managed by your team", "There is no plan limit to show.", true)
            case "api_key": return ("Grok is using an API key", "An API key has no plan limit to show.", true)
            case "model_endpoint": return ("Grok is using a custom model endpoint", "There is no plan limit to show.", true)
            case "self_metered": return ("Grok meters this sign-in itself", "There is no plan limit to show.", true)
            default: return ("Grok reported no plan limit", "There is no plan limit to show.", true)
            }
        }
        switch detail {
        case "not_installed":
            return ("The grok command was not found", "Install Grok Build, or put grok in ~/.local/bin.", true)
        case "unsupported":
            return ("This grok can't report plan usage", "Update Grok Build to see its plan limit.", true)
        case "not_signed_in":
            return ("Grok is not signed in", "Run grok in Terminal to sign in. Limits return on the next check.", false)
        case "service_unavailable":
            return ("Grok's background service did not answer", "Open Grok once, then wait for the next check.", false)
        case "timeout":
            return ("Grok limits check timed out", retry, false)
        case "no_billing_data":
            return ("Grok reported no billing data", retry, false)
        case "partial":
            return ("Grok reported only part of its usage", retry, false)
        case "invalid_reply":
            return ("Grok returned limits this app can't read", "grok may have changed its output. " + retry, false)
        default:
            return ("Grok limits check failed", "grok usage ended with an error. " + retry, false)
        }
    }

    /// The few words a calm state's one row carries beside "Grok", or nil for a state that is not
    /// calm. Empty states have words too, so the two tables stay the same set of states, though an
    /// empty Grok is never drawn.
    static func calmReason(state: String, detail: String) -> String? {
        if state == "empty" { return "No plan limit" }
        switch detail {
        case "not_installed": return "grok not found"
        case "unsupported": return "Can't report plan usage"
        default: return nil
        }
    }

    /// The strip's one line when Grok is the only provider shown and has neither figures nor a
    /// status block.
    static func emptyStripText(enabled: Bool, installed: Bool) -> String {
        guard enabled else { return "Grok limits are switched off in Settings" }
        return installed ? "No Grok limit data yet" : words(state: "failed", detail: "not_installed").title
    }

    /// Whether the timer should skip this check: the last one ended in a calm refusal or found no
    /// plan limit, less than six hours ago. Empty is counted too, unlike Antigravity's: an empty
    /// Grok is hidden, and without the wait grok would start 96 times a day for nothing on screen.
    /// Opening the panel still asks. A status stamped in the future does not count.
    static func scheduledWaits(after status: LimitsStatus?, now: Double) -> Bool {
        guard let status, status.state == "empty"
                || (status.state == "failed" && words(state: status.state, detail: status.detail).calm)
        else { return false }
        return (0..<AntigravityLimits.settledRecheck).contains(now - status.ts)
    }
}
