import Foundation

/// What the app may spend while nobody looks at it: panel and Settings closed, only the menu bar
/// icon on screen. The 0.4 s state tick, a file stat each and a redraw of the icon when something
/// changed cost well under one percent of a core; anything above the budget is per-frame work
/// that should have stopped with the window — the hidden panel's pets once ran SwiftUI layout ten
/// times a second and held 40–80 % of a core around the clock.
enum IdleCPU {
    /// Percent of one core, averaged over the measured stretch.
    static let budgetPercent = 5.0

    /// CPU seconds (user + system) as a share of the wall-clock seconds they were spent in.
    static func percent(cpuSeconds: Double, wallSeconds: Double) -> Double {
        guard wallSeconds > 0, cpuSeconds.isFinite, wallSeconds.isFinite else { return 0 }
        return max(0, cpuSeconds) / wallSeconds * 100
    }

    static func withinBudget(_ percent: Double) -> Bool { percent <= budgetPercent }

    /// CPU time this process has used so far.
    static func processSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
