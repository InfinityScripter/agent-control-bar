import Foundation

/// One banner when a five-hour limit that ran low comes back. The reset time is saved while the
/// figures are fresh and spoken of when it comes: by then nobody may be using the agent, so nothing
/// newer would arrive to say so. Pure state, stored by the controller like `PaceAlertTracker`.
struct LimitBackTracker: Equatable {
    private struct Record: Equatable {
        var resets: Double
        var said: Bool
    }
    private var windows: [String: Record] = [:]

    init(json: [String: Any]? = nil) {
        guard json?["version"] as? Int == 1,
              let records = json?["windows"] as? [String: Any] else { return }
        for (key, value) in records {
            guard let record = value as? [String: Any],
                  let resets = record["resets"] as? NSNumber, resets.doubleValue.isFinite,
                  let said = record["said"] as? Bool else { continue }
            windows[key] = Record(resets: resets.doubleValue, said: said)
        }
    }

    var json: [String: Any] {
        ["version": 1, "windows": windows.mapValues { ["resets": $0.resets, "said": $0.said] }]
    }

    /// The providers whose banner is due now. `shown` is `LimitsBoard.shown(at:)`, so a hidden
    /// provider gets none. Antigravity's buckets are model quotas and a reserve is another pool.
    mutating func consume(_ shown: [(set: LimitsSet, windows: [NamedWindow])], now: Double) -> [String] {
        var due: [String] = []
        for entry in shown where entry.set.provider != Provider.antigravity.id {
            let provider = entry.set.provider
            let ordinary = entry.windows.filter { !$0.key.hasPrefix("reserve:") }
            if let five = ordinary.first(where: { $0.minutes == 300 }),
               now - (five.ts ?? entry.set.ts) <= PaceAlertTracker.freshFor,
               let resets = five.window.resets, resets > now {
                if five.window.remaining <= 10 {
                    let said = windows[provider].map {
                        $0.said && abs($0.resets - resets) < PaceAlertTracker.sameWindow
                    } ?? false
                    windows[provider] = Record(resets: resets, said: said)
                } else if windows[provider]?.said == false {
                    windows[provider] = nil   // already back, ahead of the saved time
                }
            }
            guard let record = windows[provider], !record.said else { continue }
            // A week or a month spent past that moment keeps the five hours shut.
            if ordinary.contains(where: {
                ($0.minutes ?? 0) > 300 && $0.key != "seven_day_fable" && $0.window.remaining == 0
                    && ($0.window.resets ?? .infinity) > record.resets
            }) {
                windows[provider] = nil
            } else if record.resets <= now {
                windows[provider]?.said = true
                // Long after the reset, as when the Mac slept through it, this is no longer news.
                if now - record.resets <= PaceAlertTracker.freshFor { due.append(provider) }
            }
        }
        return due
    }
}
