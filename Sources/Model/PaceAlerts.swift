import Foundation

/// A warning that a weekly limit is going faster than its week.
///
/// The line on a limit bar says this to someone looking at the panel. This is for someone who is
/// not: three moments in a week worth an interruption, each said once.
struct PaceAlert: Equatable {
    /// How far through the limit a warning is given. The raw value is the share used that
    /// reaches it, so the last one — a tenth left — is 90.
    enum Stage: Int, CaseIterable {
        case third = 30, half = 50, tenthLeft = 90
    }

    let provider: String
    let stage: Stage
    /// What is used and how much of the week is left, in percent, at the moment of the warning.
    let used: Int
    let timeLeft: Int
    let resets: Double

    /// The banner's two lines. `agent` is the provider's display name and `resetsIn` the
    /// countdown the panel shows, both worded by the caller, which owns those words.
    func title(agent: String) -> String {
        stage == .tenthLeft ? "\(agent): \(100 - used)% of the weekly limit left"
                            : "\(agent): \(used)% of the weekly limit used"
    }

    func body(resetsIn: String) -> String {
        used == 100 ? "It is used up with \(timeLeft)% of the week still ahead. It resets in \(resetsIn)." :
        "\(timeLeft)% of the week is still ahead. At this pace the limit runs out before it resets in \(resetsIn)."
    }
}

/// Which warnings have been given, so each is given once per week. Pure state: the controller
/// owns storage and posts only after saving this snapshot, as it does for reset announcements.
struct PaceAlertTracker {
    private struct Record {
        /// When the warned window resets: what tells one week from the next.
        var resets: Double
        var stage: Int
    }
    private var windows: [String: Record] = [:]

    /// A reset time read on two polls of one window can differ by seconds; a week later it
    /// differs by a week. An hour tells the two apart with room on both sides.
    private static let sameWindow: Double = 3600

    /// How old a figure may be and still be warned about. Several polls fit in it, and an older
    /// one may predate an early reset by the vendor.
    private static let freshFor: Double = 3600

    init(json: [String: Any]? = nil) {
        guard json?["version"] as? Int == 1,
              let records = json?["windows"] as? [String: Any] else { return }
        for (key, value) in records {
            guard let record = value as? [String: Any],
                  let resets = record["resets"] as? NSNumber, resets.doubleValue.isFinite,
                  let stage = record["stage"] as? Int,
                  PaceAlert.Stage(rawValue: stage) != nil else { continue }
            windows[key] = Record(resets: resets.doubleValue, stage: stage)
        }
    }

    var json: [String: Any] {
        ["version": 1, "windows": windows.mapValues { ["resets": $0.resets, "stage": $0.stage] }]
    }

    /// The warnings due now. `shown` is `LimitsBoard.shown(at:)`, so a hidden provider is warned
    /// about nothing, and neither is a stale figure. Only the account's own week counts: a model's
    /// slice of it (which is what every Antigravity bucket is) and a reserve pool run on other
    /// rules, and the five-hour window comes back before a warning about it could change anything.
    ///
    /// A warning needs both halves at once: the stage reached AND spending ahead of the week.
    /// Half the limit gone on the fifth day is how a week is supposed to go. And only the
    /// furthest stage reached is said — going from 20% to 55% between two polls is one warning,
    /// about the half, with the third counted as given.
    mutating func consume(_ shown: [(set: LimitsSet, windows: [NamedWindow])], now: Double) -> [PaceAlert] {
        var due: [PaceAlert] = []
        for entry in shown where entry.set.provider != Provider.antigravity.id {
            for window in entry.windows where Self.isAccountWeek(window) {
                guard now - (window.ts ?? entry.set.ts) <= Self.freshFor,
                      let resets = window.window.resets, resets > now,
                      window.pace(at: now) == .ahead,
                      let timeLeft = window.timeLeftPercent(at: now),
                      let stage = PaceAlert.Stage.allCases.last(where: { window.window.used >= $0.rawValue })
                else { continue }
                let used = 100 - window.window.remaining   // held to 0…100, like the bar
                let key = entry.set.provider + ":" + window.key
                let said = windows[key].flatMap { abs($0.resets - resets) < Self.sameWindow ? $0.stage : nil } ?? 0
                guard stage.rawValue > said else { continue }
                windows[key] = Record(resets: resets, stage: stage.rawValue)
                due.append(PaceAlert(provider: entry.set.provider, stage: stage, used: used,
                                     timeLeft: timeLeft, resets: resets))
            }
        }
        return due
    }

    static func isAccountWeek(_ window: NamedWindow) -> Bool {
        window.minutes == 10080 && window.key != "seven_day_fable" && !window.key.hasPrefix("reserve:")
    }
}
