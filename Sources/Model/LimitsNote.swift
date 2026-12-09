import Foundation

/// The words under the limits strip about how old its figures are.
enum LimitsNote {
    /// How old a figure is. Short: the line shares the footer with two buttons across 300pt, and
    /// "measured 4 minutes ago" truncated to "Limits measured 2…", which says nothing at all.
    static func age(of ts: Double, now: Double) -> String {
        let minutes = (now - ts).clampedInt / 60
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        // Rolled up past an hour for the same reason the panel's reset countdown drops the minutes
        // past a day: a Codex snapshot is allowed to be days old while its weekly window is still
        // open, and "8640 min ago" is arithmetic in a line that has to fit beside two buttons.
        let hours = minutes / 60
        return hours < 24 ? "\(hours)h ago" : "\(hours / 24)d ago"
    }

    /// The footer line. Only one group is ever drawn without a header — a lone Claude, or the
    /// provider behind the switcher's tabs — and a header carries its own provider's age, so the
    /// footer dates one provider and needs no name: there is nothing on screen to tell it from.
    /// Each provider is dated by its own stamp: one shared "oldest" stamp once let a Claude poll
    /// that stopped a day ago make live Codex figures read "1d ago".
    static func footer(age: String) -> String { "Limits · " + age }
}
