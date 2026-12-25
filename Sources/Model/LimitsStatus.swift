import Foundation

/// How the last provider limits poll ended, as scripts/mcpbar.py wrote it to limits-status.json.
/// Written on every poll, including the ones that leave limits.json alone — so the figures on
/// screen can be old while this says why they stopped moving.
struct LimitsStatus: Equatable {
    /// ok | no-login | failed | empty — the script's word, kept as a string like every status
    /// that crosses the JSON border.
    let state: String
    /// When the poll ran, epoch seconds.
    let ts: Double
    /// The short reason: "no token", the exception class name, "no windows"; "" for ok.
    let detail: String

    init?(json: [String: Any]) {
        guard let state = json["state"] as? String else { return nil }
        self.state = state
        self.ts = (json["ts"] as? NSNumber)?.doubleValue ?? 0
        self.detail = json["detail"] as? String ?? ""
    }
}

/// The block the panel draws over the limits strip when the poll brought no figures.
struct LimitsNotice: Equatable {
    let title: String
    let hint: String
    /// Only a signed-out Claude Code can be fixed from the panel; a network failure cannot.
    let offerSignIn: Bool
    /// A lasting state rather than a failure — Antigravity not offered in this region, say — drawn
    /// as a quiet grey line, not the orange warning a broken poll gets.
    var calm = false
    /// A calm state's few words for the one row it is drawn as ("Not available in your region");
    /// the title and hint go to its tooltip.
    var reason: String? = nil
}

extension LimitsStatus {
    /// nil when there is nothing to explain: the poll succeeded, the API poll is switched off (the
    /// file may still say no-login from before the switch), or the backend is too old to write the
    /// file at all. `figuresTs` is the stamp of limits.json, nil when there are no figures — the
    /// hint never invents an age.
    ///
    /// Also nil when the figures are newer than the poll: limits.json has a second writer, the
    /// statusLine capture, and while it keeps the figures moving a block saying they stopped
    /// would sit over live numbers.
    static func notice(_ status: LimitsStatus?, oauthLimits: Bool, figuresTs: Double?, now: Double,
                       provider: String = "claude") -> LimitsNotice? {
        if wordTable(provider) != nil {
            return tableNotice(status, provider: provider, enabled: oauthLimits, figuresTs: figuresTs, now: now)
        }
        if provider == "codex" {
            guard oauthLimits, let status, status.state != "ok" else { return nil }
            let reason: String
            switch status.detail {
            case "timeout": reason = "request timed out"
            case "not_installed": reason = "Codex could not be found"
            case "connection_unavailable", "connection_closed": reason = "Codex could not be reached"
            case "invalid_reply": reason = "unexpected response"
            default: reason = "Codex could not read account limits"
            }
            let title = status.state == "empty" ? "Codex returned no limit windows"
                : "Codex limits update failed: " + reason
            let hint = (figuresTs.map { "Showing figures from \(LimitsNote.age(of: $0, now: now))." } ?? "No figures yet.")
                + " Check your connection and sign-in in Codex. Retrying in a few minutes."
            return LimitsNotice(title: title, hint: hint, offerSignIn: false)
        }
        guard let status = explainable(status, oauthLimits: oauthLimits, figuresTs: figuresTs) else { return nil }
        let figuresAge = figuresTs.map { LimitsNote.age(of: $0, now: now) }
        if signedOutShown(status, oauthLimits: oauthLimits, figuresTs: figuresTs) {
            let hint = figuresAge.map { "Limits stopped updating \($0). Sign in to resume." }
                ?? "Sign in to see limits."
            return LimitsNotice(title: "Claude Code is not signed in", hint: hint, offerSignIn: true)
        }
        let title = status.state == "empty"
            ? "The usage endpoint returned no limit windows"
            : "Limits poll failed" + (status.detail.isEmpty ? "" : ": " + status.detail)
        let hint = (figuresAge.map { "Showing figures from \($0)." } ?? "No figures yet.")
            + " The next poll is a few minutes away."
        return LimitsNotice(title: title, hint: hint, offerSignIn: false)
    }

    /// Whether the one signed-out banner is due for this status. Only a poll made since launch
    /// counts: the first tick reads the file the previous run left behind, before this launch's
    /// own poll has answered, and a banner off that file announces a sign-out that may be over.
    /// Gated like the block, so the banner never says what the panel does not show.
    static func signedOutBannerDue(_ status: LimitsStatus?, oauthLimits: Bool, figuresTs: Double?,
                                   launchedAt: Double, claudeShown: Bool = true) -> Bool {
        guard let status, signedOutShown(status, oauthLimits: oauthLimits, figuresTs: figuresTs,
                                         claudeShown: claudeShown) else { return false }
        // The script stamps whole seconds, so a poll answered within the launch second carries a
        // stamp just below launchedAt and must still count as this launch's.
        return status.ts >= launchedAt.rounded(.down)
    }

    /// Whether anything on screen — the panel block, the one banner, the menu bar sign — may say
    /// Claude Code is signed out. One rule for all three, so the icon never says what the panel
    /// does not show. A hidden Anthropic says it nowhere: the banner would open a panel without the
    /// block it points at.
    static func signedOutShown(_ status: LimitsStatus?, oauthLimits: Bool, figuresTs: Double?,
                               claudeShown: Bool = true) -> Bool {
        claudeShown && explainable(status, oauthLimits: oauthLimits, figuresTs: figuresTs)?.state == "no-login"
    }

    static let menuBarTip = "Claude Code is not signed in — open the panel to sign in"

    private static func explainable(_ status: LimitsStatus?, oauthLimits: Bool, figuresTs: Double?) -> LimitsStatus? {
        guard oauthLimits, let status, status.state != "ok" else { return nil }
        if let figuresTs, figuresTs > status.ts { return nil }
        return status
    }

    /// What the strip says when it has no figures to draw. A poll that found no login names the
    /// cause; a poll that failed or came back empty says only that there are no figures, because
    /// the block above already names the real (network, endpoint) cause — asking "is Claude Code
    /// signed in?" under it pointed at the wrong fix.
    static func emptyStripText(_ status: LimitsStatus?, oauthLimits: Bool) -> String {
        guard oauthLimits else { return "Limits are switched off in Settings" }
        switch status?.state {
        case "no-login": return "Claude Code is not signed in — sign in to see limits"
        case "failed", "empty": return "No figures yet"
        default: return "No data yet — is Claude Code signed in?"
        }
    }

    /// The line under the Settings switch: the outcome of the last poll and, when it brought
    /// nothing, how old the figures on screen are. "" without a status file.
    static func pollLine(_ status: LimitsStatus?, polledAge: String, figuresAge: String?) -> String {
        guard let status else { return "" }
        switch status.state {
        case "ok": return "Last poll: ok · " + polledAge
        case "no-login": return "Last poll: not signed in" + figuresSuffix(figuresAge)
        case "empty": return "Last poll: no limit windows" + figuresSuffix(figuresAge)
        case "failed":
            let reason = status.detail.isEmpty ? "failed" : "failed (\(status.detail))"
            return "Last poll: " + reason + figuresSuffix(figuresAge)
        default: return "Last poll: " + status.state + figuresSuffix(figuresAge)
        }
    }

    private static func figuresSuffix(_ figuresAge: String?) -> String {
        figuresAge.map { " · figures from \($0)" } ?? ""
    }
}

extension LimitsStatus {
    typealias Words = (title: String, hint: String, calm: Bool)

    /// The word tables of the providers checked through another app — agy, grok, opencode.ai — nil
    /// for Claude and Codex, whose notices have rules of their own. One switch, so a provider added
    /// later cannot fall through to Claude's sign-in block by being forgotten in one of the callers.
    static func wordTable(_ provider: String)
        -> (words: (String, String) -> Words, reason: (String, String) -> String?)? {
        switch provider {
        case Provider.antigravity.id: return (AntigravityLimits.words, AntigravityLimits.calmReason)
        case Provider.grok.id: return (GrokLimits.words, GrokLimits.calmReason)
        case Provider.opencode.id: return (OpenCodeLimits.words, OpenCodeLimits.calmReason)
        default: return nil
        }
    }

    /// Whether the provider is left out of the panel and the Usage window for this status. Grok and
    /// OpenCode Go answer `empty` when this sign-in has no plan limit or no subscription at all: a
    /// lasting fact about an agent the person may not even use, which a grey row would announce
    /// forever. Antigravity's empty still gets its calm row, as before. Only the drawing hides:
    /// the provider stays in the panel's set, so its checks go on and a new plan shows up.
    static func hides(_ status: LimitsStatus?, provider: String) -> Bool {
        status?.state == "empty" && (provider == Provider.grok.id || provider == Provider.opencode.id)
    }

    /// The block over the strip for antigravity/limits-status.json. Nil when the switch is off (or
    /// agy is missing, which the caller folds into `enabled`), when there is no status file yet, or
    /// when the last check worked. The single writer stamps the status after the figures, so unlike
    /// Claude's there is no newer second source to step aside for.
    static func antigravityNotice(_ status: LimitsStatus?, enabled: Bool, figuresTs: Double?,
                                  now: Double) -> LimitsNotice? {
        tableNotice(status, provider: Provider.antigravity.id, enabled: enabled, figuresTs: figuresTs, now: now)
    }

    /// Antigravity's rule for every provider with a word table, plus `hides`.
    static func tableNotice(_ status: LimitsStatus?, provider: String, enabled: Bool, figuresTs: Double?,
                            now: Double) -> LimitsNotice? {
        guard enabled, let status, status.state != "ok", !hides(status, provider: provider),
              let table = wordTable(provider) else { return nil }
        let words = table.words(status.state, status.detail)
        let age = figuresTs.map { "Showing figures from \(LimitsNote.age(of: $0, now: now)). " } ?? ""
        return LimitsNotice(title: words.title, hint: age + words.hint, offerSignIn: false, calm: words.calm,
                            reason: table.reason(status.state, status.detail))
    }

    /// The line under a Settings switch for a provider with a word table. "" without a status file,
    /// so a Mac where the provider has never been asked shows no line rather than a wrong one. An
    /// empty status is named here, the one place that says why a hidden provider is missing.
    static func pollLine(_ status: LimitsStatus?, polledAge: String, provider: String) -> String {
        guard let status, let table = wordTable(provider) else { return "" }
        if status.state == "ok" { return "Last check: ok · " + polledAge }
        return "Last check \(polledAge): " + table.words(status.state, status.detail).title
    }
}

struct CodexLimitsPoll {
    private var startedAt = -Double.infinity
    private var running = false

    /// `force` is the Usage window's refresh button: a person asking for limits now is not the
    /// panel being opened twice in a minute, so it skips the debounce — but never the single
    /// flight, and it restarts the debounce for everyone else.
    mutating func begin(now: Double, force: Bool = false) -> Bool {
        guard !running, force || now - startedAt >= 60 else { return false }
        startedAt = now
        running = true
        return true
    }

    mutating func finish() { running = false }

    /// A request is on its way: what the Usage window spins its refresh button on.
    var inFlight: Bool { running }
}

/// When a Claude limits request may start. Claude's poll keeps its state on the controller
/// (`lastLimitsPoll`, which the rollover check and the sign-in action also write), so this is
/// the rule alone.
///
/// The single flight is here because of the Usage window: its refresh button skips the minute,
/// and without this a press right after the window's own opening poll put two requests on the
/// same endpoint at once — the one this app is rate limited on.
enum ClaudeLimitsPoll {
    /// A request still unanswered after this long is given up on: the single flight must not turn
    /// one hung process into no polls at all.
    static let giveUpAfter: Double = 120

    static func inFlight(now: Double, lastStart: Double, running: Bool) -> Bool {
        running && now - lastStart < giveUpAfter
    }

    /// `force` is the refresh button: it skips the minute, never a request already on its way.
    static func mayStart(now: Double, lastStart: Double, running: Bool, force: Bool) -> Bool {
        !inFlight(now: now, lastStart: lastStart, running: running) && (force || now - lastStart >= 60)
    }
}
