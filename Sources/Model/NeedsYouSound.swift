import Foundation

// The "needs you" cue: one sound when a session starts waiting for the user's permission.
// Pure decisions here so the model check covers them; the controller only plays.
enum NeedsYouSound {
    // macOS's own alert sounds (/System/Library/Sounds), so there is nothing to bundle or
    // license and a click on the menu item previews the pick. Six of the fourteen: the short,
    // neutral ones. Basso, Sosumi and Funk read as errors, and the crab is not reporting one.
    static let choices = ["Tink", "Purr", "Ping", "Glass", "Hero", "Submarine"]
    static let defaultChoice = "Tink"   // half a second, light, unlike the completion chime
    static let volume: Float = 0.7      // the completion clip's level; the two should sit together

    // Apps whose tabs hide each other. Editors, desktop apps and T3 Code are left out on purpose.
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.github.wez.wezterm",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty", "co.zeit.hyper", "org.tabby",
    ]

    /// Whether this tick entered a confirmed wait since the previous effective state.
    ///
    /// Effective state keeps an ambiguous Codex PermissionRequest silent and also covers a
    /// pending Question while the hook's raw state says the agent is working. `frontmost` is
    /// the app the user is looking at: when it is the very terminal or
    /// desktop app that hosts the session, the prompt is already on their screen and a sound
    /// is noise — the cue is for the session behind another window.
    ///
    /// Two ways to recognise that host, because each misses what the other catches. The recorded
    /// bundle id is wrong when a launcher is wrapped around the app: the session file then names
    /// the launcher, and the app in front never matches it. `frontmostHosts` — the app in front
    /// is an ancestor of the session's process — sees through that, but cannot replace the
    /// string: iTerm's shells hang off a detached server and tmux's off its own, so their tree
    /// never reaches the terminal window.
    ///
    /// A terminal in front proves nothing once `tabsInHost`, its tabs with a live agent, is more
    /// than one: the prompt may be in a tab behind the one on screen.
    static func shouldCue(prevState: String?, effective: String,
                          hostBundle: String, frontmost: String?, frontmostHosts: Bool = false,
                          tabsInHost: Int = 1) -> Bool {
        guard effective == "permission", prevState != "permission" else { return false }
        if tabsInHost > 1, terminals.contains(hostBundle) { return true }
        if !hostBundle.isEmpty, let front = frontmost, front == hostBundle { return false }
        return !frontmostHosts
    }
}
