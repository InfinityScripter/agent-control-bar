import Foundation

/// The first run, and what an empty Live list says. Session hooks are set up by a copy in
/// Applications only, so only its launches count: a try from the disk image or Downloads leaves
/// the real first run, with its five minutes and open panel, still ahead.
enum FirstRun {
    private static let key = "lastRunVersion"

    /// No installed copy has run here yet.
    static func isDue(_ defaults: UserDefaults) -> Bool { defaults.string(forKey: key) == nil }

    /// Any app bundle, one on the disk image too: its panel is where the move to Applications is
    /// asked for. A bare binary is a diagnostic run.
    static func opensPanel(bundled: Bool, _ defaults: UserDefaults) -> Bool { bundled && isDue(defaults) }

    /// Records an installed copy's launch and returns the version recorded before it. Nil on the
    /// first one, and for a copy outside Applications, which records nothing.
    static func record(_ version: String, installed: Bool, in defaults: UserDefaults) -> String? {
        guard installed else { return nil }
        let last = defaults.string(forKey: key)
        defaults.set(version, forKey: key)
        return last
    }

    static func emptyHint(installed: Bool) -> String {
        installed
            ? "Send a prompt in a new chat. If it doesn’t appear here, check which agents are connected in Settings."
            : "Drag the app to Applications and open it from there. This copy doesn’t set up session hooks."
    }
}
