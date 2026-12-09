import Foundation

extension NamedWindow {
    /// One entry of the `windows` array in antigravity/limits.json, as scripts/mcpbar_antigravity.py
    /// writes it from one bucket of `agy usage --json`: the bucket's kind, its cleaned name and a
    /// percentage, plus a reset and a length only when agy said them unambiguously.
    ///
    /// No badge: a badge is what earns a tile Fable's tint in the strip, and an Antigravity bucket
    /// is a model's quota of its own, not a slice of somebody's week.
    init?(antigravity object: [String: Any]) {
        guard let kind = object["kind"] as? String, !kind.isEmpty,
              let window = LimitWindow(json: object) else { return nil }
        let minutes = (object["window_minutes"] as? NSNumber)?.intValue
        let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.init(key: kind, title: name ?? "Quota", badge: nil,
                  minutes: minutes.flatMap { $0 > 0 ? $0 : nil }, window: window)
    }
}

extension LimitsSet {
    /// antigravity/limits.json. The writer only keeps it while agy reports percentages, so a file
    /// with nothing readable in it is no set at all rather than an empty group.
    ///
    /// A repeated title or kind is dropped: a tile is identified by its title in the panel and a
    /// window by its key in the one-line summary, and two tiles answering to one name would make
    /// both of those ambiguous. The writer already keeps them unique; this is the reader not
    /// trusting a file it did not write.
    init?(antigravity root: [String: Any]) {
        guard let raw = root["windows"] as? [Any] else { return nil }
        var titles = Set<String>(), keys = Set<String>()
        let windows = raw.compactMap { ($0 as? [String: Any]).flatMap(NamedWindow.init(antigravity:)) }
            .filter { titles.insert($0.title).inserted && keys.insert($0.key).inserted }
        guard !windows.isEmpty else { return nil }
        self.init(provider: Provider.antigravity.id, windows: windows,
                  source: root["source"] as? String ?? "",
                  ts: (root["ts"] as? NSNumber)?.doubleValue ?? 0, plan: nil)
    }
}

/// The rules for Antigravity's limits that are not about the file: how often agy is asked, where
/// it is looked for, which buckets the strip has room for, and what each outcome is called.
enum AntigravityLimits {
    /// Every check starts agy whole (about 1.5 s) and agy reports its own usage to Google, while a
    /// refusal like "not in your region" does not change from one minute to the next.
    static let pollInterval: Double = 900
    /// Opening the panel asks again at most this often: thirty opens an hour cost twelve agy starts
    /// at most, where Codex's minute would have cost thirty.
    static let openDebounce: Double = 300
    /// How often the timer asks again after a refusal the next check will not change — region,
    /// licence, account. At 15 minutes that was 96 agy starts a day for the same grey line.
    static let settledRecheck: Double = 6 * 3600

    /// Whether a check nobody asked for (the timer, the app's launch) should skip agy this time:
    /// the last check ended in a calm refusal less than `settledRecheck` ago. Opening the panel and
    /// the Settings switch still ask, so someone who just fixed the cause sees it within minutes.
    /// A status stamped in the future does not count, or a clock set back would stop the timer.
    static func scheduledWaits(after status: LimitsStatus?, now: Double) -> Bool {
        guard let status, status.state == "failed",
              words(state: status.state, detail: status.detail).calm else { return false }
        return (0..<settledRecheck).contains(now - status.ts)
    }
    /// How many of agy's buckets get a row. Its list can run to a bucket per model, and every row
    /// is 22pt taken from the session list's height cap; three is what the tiles had room for.
    static let panelRows = 3
    /// What the panel reserves for the orange block before laying it out (panelStripExtra): the
    /// tallest block the words make, a two-line hint at 65pt, and a point to spare. The model check
    /// measures every one of them against this. A calm state is not a block but a row of the
    /// strip, 34pt, which LimitsStripLayout reserves.
    static let noticeHeight: CGFloat = 66

    /// The same places scripts/mcpbar_antigravity.py looks first, so the app never starts a check
    /// the script would answer with not_installed. The script also tries PATH, which a GUI app's
    /// stripped environment would not have anyway.
    static func binaryCandidates(home: String) -> [String] {
        [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
    }

    static func installed(home: String, exists: (String) -> Bool) -> Bool {
        binaryCandidates(home: home).contains(where: exists)
    }

    /// The fullest `panelRows` windows, shown in the file's (the server's) order. Fullest because
    /// the strip is for "am I about to run out"; the rule is LimitsSet.fullest, which also picks
    /// Claude's and Codex's extra rows.
    static func panelWindows(_ windows: [NamedWindow]) -> [NamedWindow] {
        LimitsSet.fullest(windows, keep: panelRows)
    }

    /// What the panel and Settings call each outcome the script writes. `calm` is for a state the
    /// next check will not change — no region, no licence, no agy — which an orange warning would
    /// announce every time the panel opens for as long as it lasts. A category this build does
    /// not know reads as a plain failure, so a newer script cannot make the block go quiet.
    static func words(state: String, detail: String) -> (title: String, hint: String, calm: Bool) {
        let retry = "Next check in 15 min."
        if state == "empty" {
            return detail == "amount_only"
                ? ("Antigravity reports quota as counts only", "Only percentage limits can be drawn as bars.", true)
                : ("Antigravity reported no limits", retry, true)
        }
        switch detail {
        case "region_unavailable":
            return ("Antigravity is not available in your region",
                    "Limits will appear when Antigravity works for this account.", true)
        case "ineligible":
            return ("This account can't use Antigravity",
                    "Limits will appear once Antigravity accepts this account.", true)
        case "not_signed_in":
            return ("Antigravity is not signed in",
                    "Run agy in Terminal to sign in. Limits return on the next check.", false)
        case "no_license":
            return ("This account has no Antigravity license", "Limits will appear once the account has access.", true)
        case "unsupported_auth":
            return ("Antigravity limits need a Google sign-in",
                    "agy is using an API key, which has no account quota to show.", true)
        case "no_quota":
            return ("Antigravity has no quota for this account",
                    "Limits will appear once Antigravity reports a quota.", true)
        case "backend_unavailable":
            return ("Antigravity's quota service is unavailable", retry, false)
        case "timeout":
            return ("Antigravity limits check timed out", retry, false)
        case "invalid_reply":
            return ("Antigravity returned limits this app can't read",
                    "agy may have changed its output. " + retry, false)
        case "not_installed":
            return ("The agy command was not found", "Install the Antigravity CLI, or put agy in ~/.local/bin.", true)
        default:
            return ("Antigravity limits check failed", "agy usage ended with an error. " + retry, false)
        }
    }

    /// The few words a calm state's one row carries beside "Antigravity", or nil for a state that
    /// is not calm. A separate table rather than a fourth part of `words`: the model check holds
    /// the two to the same set of states.
    static func calmReason(state: String, detail: String) -> String? {
        if state == "empty" { return detail == "amount_only" ? "Quota is counts only" : "No limits reported" }
        switch detail {
        case "region_unavailable": return "Not available in your region"
        case "ineligible": return "Account not eligible"
        case "no_license": return "No license on this account"
        case "unsupported_auth": return "Needs a Google sign-in"
        case "no_quota": return "No quota for this account"
        case "not_installed": return "agy not found"
        default: return nil
        }
    }

    /// The strip's one line when Antigravity is the only provider shown and has neither figures nor
    /// a status block. Without agy no check will ever run, so "no data yet" would promise one.
    static func emptyStripText(enabled: Bool, installed: Bool) -> String {
        guard enabled else { return "Antigravity limits are switched off in Settings" }
        return installed ? "No Antigravity limit data yet" : words(state: "failed", detail: "not_installed").title
    }
}

/// When an Antigravity limits check may start: one at a time, and an opening panel no more often
/// than `AntigravityLimits.openDebounce`. Codex's rule with a longer pause, for the reasons there.
struct AntigravityLimitsPoll {
    private var startedAt = -Double.infinity
    private var running = false

    /// `force` is the Settings switch being turned on: someone who just asked for limits should not
    /// wait out the pause — but a check already on its way is never doubled.
    mutating func begin(now: Double, force: Bool = false) -> Bool {
        guard !running, force || now - startedAt >= AntigravityLimits.openDebounce else { return false }
        startedAt = now
        running = true
        return true
    }

    mutating func finish() { running = false }

    var inFlight: Bool { running }
}

extension LimitsStatus {
    /// The block over the strip for antigravity/limits-status.json. Nil when the switch is off (or
    /// agy is missing, which the caller folds into `enabled`), when there is no status file yet, or
    /// when the last check worked. The single writer stamps the status after the figures, so unlike
    /// Claude's there is no newer second source to step aside for.
    static func antigravityNotice(_ status: LimitsStatus?, enabled: Bool, figuresTs: Double?,
                                  now: Double) -> LimitsNotice? {
        guard enabled, let status, status.state != "ok" else { return nil }
        let words = AntigravityLimits.words(state: status.state, detail: status.detail)
        let age = figuresTs.map { "Showing figures from \(LimitsNote.age(of: $0, now: now)). " } ?? ""
        return LimitsNotice(title: words.title, hint: age + words.hint, offerSignIn: false, calm: words.calm,
                            reason: AntigravityLimits.calmReason(state: status.state, detail: status.detail))
    }

    /// The line under the Settings switch. "" without a status file, so a Mac where agy has never
    /// been asked shows no line rather than a wrong one.
    static func antigravityPollLine(_ status: LimitsStatus?, polledAge: String) -> String {
        guard let status else { return "" }
        if status.state == "ok" { return "Last check: ok · " + polledAge }
        return "Last check \(polledAge): " + AntigravityLimits.words(state: status.state, detail: status.detail).title
    }
}
