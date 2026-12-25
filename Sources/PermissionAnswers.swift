import Foundation

// Answering Claude Code's permission prompts from the panel: the app's half of hooks/answer.js.

extension StatusController {
    private var asksFolder: String { (root as NSString).appendingPathComponent("asks.d") }

    /// The folder is the switch the hook looks at, so there is no second copy of it to disagree with.
    var answersPrompts: Bool { FileManager.default.fileExists(atPath: asksFolder) }

    func setAnswersPrompts(_ on: Bool) {
        do {
            if on {
                try FileManager.default.createDirectory(atPath: asksFolder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } else if answersPrompts {
                try FileManager.default.removeItem(atPath: asksFolder)
            }
        } catch {
            NSLog("ClaudeControlBar: could not switch answers in the panel: \(error)")
        }
        loadAsks()
        refreshCounts()
    }

    /// An ask never changes once written, so a file already read costs a name in a listing.
    func loadAsks() {
        let fm = FileManager.default
        let names = Set((try? fm.contentsOfDirectory(atPath: asksFolder)) ?? [])
        func remove(_ name: String) { try? fm.removeItem(atPath: (asksFolder as NSString).appendingPathComponent(name)) }
        // What a hook that was killed left behind.
        for name in names where name.hasSuffix(".answer") {
            let id = String(name.dropLast(".answer".count))
            if PermissionAsk.isID(id), !names.contains(id + ".json") { remove(name) }
        }
        asks = names.filter { $0.hasSuffix(".json") }.compactMap { name in
            if let known = asks.first(where: { $0.id + ".json" == name }) { return known }
            return fm.contents(atPath: (asksFolder as NSString).appendingPathComponent(name))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { PermissionAsk(json: $0, name: name) }
        }.filter { ask in
            guard pidAlive(ask.pid) else { remove(ask.id + ".json"); return false }
            return !answeredAsks.contains(ask.id)
        }
    }

    /// One answer per ask: the id is drawn by the hook for this prompt alone, and the hook that
    /// waits for it is gone after the first.
    func answer(_ ask: PermissionAsk, allow: Bool) {
        guard asks.contains(ask) else { return }
        let path = (asksFolder as NSString).appendingPathComponent(ask.id + ".answer")
        let temporary = path + ".tmp"
        guard FileManager.default.createFile(atPath: temporary, contents: Data((allow ? "allow" : "deny").utf8),
                                             attributes: [.posixPermissions: 0o600]),
              rename(temporary, path) == 0
        else {
            NSLog("ClaudeControlBar: could not write the answer to a permission prompt")
            return
        }
        answeredAsks.insert(ask.id)
        loadAsks()
        refreshCounts()
    }
}
