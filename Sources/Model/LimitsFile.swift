import Foundation

extension NamedWindow {
    /// One entry of the `windows` array in the limits.json files mcpbar_antigravity.py,
    /// mcpbar_grok.py and mcpbar_opencode.py write: a kind, a cleaned name and a percentage, plus a
    /// reset and a length only when the source said them unambiguously.
    ///
    /// No badge: a badge names a model's slice of somebody's week ("Fable · 7d"), and these windows
    /// are each a quota of their own.
    init?(windowsFile object: [String: Any]) {
        guard let kind = object["kind"] as? String, !kind.isEmpty,
              let window = LimitWindow(json: object) else { return nil }
        // Through clampedInt: a hand-edited 1e300 must read as a wrong length, not trap the app.
        let minutes = (object["window_minutes"] as? NSNumber)?.doubleValue.clampedInt
        let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.init(key: kind, title: name ?? "Quota", badge: nil,
                  minutes: minutes.flatMap { $0 > 0 ? $0 : nil }, window: window)
    }
}

extension LimitsSet {
    /// A limits.json of that shape. The writers only keep the file while the source reports
    /// percentages, so a file with nothing readable in it is no set at all rather than an empty
    /// group.
    ///
    /// A repeated title or kind is dropped: a row is read by its name in the panel and a window is
    /// found by its key in the one-line summary, and two rows answering to one name would make both
    /// of those ambiguous. The writers already keep them unique; this is the reader not trusting a
    /// file it did not write.
    ///
    /// `keepsPlan`: only Grok's file names a plan ("Team"), cleaned by its writer.
    init?(windowsFile root: [String: Any], provider: String, keepsPlan: Bool) {
        guard let raw = root["windows"] as? [Any] else { return nil }
        var titles = Set<String>(), keys = Set<String>()
        let windows = raw.compactMap { ($0 as? [String: Any]).flatMap(NamedWindow.init(windowsFile:)) }
            .filter { titles.insert($0.title).inserted && keys.insert($0.key).inserted }
        guard !windows.isEmpty else { return nil }
        let plan = keepsPlan ? (root["plan"] as? String).flatMap { $0.isEmpty ? nil : $0 } : nil
        self.init(provider: provider, windows: windows, source: root["source"] as? String ?? "",
                  ts: (root["ts"] as? NSNumber)?.doubleValue ?? 0, plan: plan)
    }

    /// antigravity/limits.json.
    init?(antigravity root: [String: Any]) {
        self.init(windowsFile: root, provider: Provider.antigravity.id, keepsPlan: false)
    }

    /// grok/limits.json: the plan's name and its monthly (or weekly) limit as one window — or, for
    /// a grok signed in through Cursor, the plan's two pools ("Cursor models", "Other models") in
    /// its place, each with the billing cycle as its length.
    init?(grok root: [String: Any]) {
        self.init(windowsFile: root, provider: Provider.grok.id, keepsPlan: true)
    }

    /// opencode/limits.json: OpenCode Go's session, weekly and monthly spend, in that order.
    init?(opencode root: [String: Any]) {
        self.init(windowsFile: root, provider: Provider.opencode.id, keepsPlan: false)
    }
}
