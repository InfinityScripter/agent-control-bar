import Foundation

/// One Bash command waiting for Allow or Deny: a file hooks/answer.js writes for as long as it waits.
struct PermissionAsk: Equatable {
    let id: String
    let session: String
    let pid: Int32
    let command: String
    let ts: Double

    /// `name` is the file's own: the answer goes back under it, so an id that is not the file's, or
    /// not the 32 hex digits the hook draws, is no ask of ours.
    init?(json: [String: Any], name: String) {
        guard let id = json["id"] as? String, name == id + ".json", Self.isID(id),
              let session = json["session"] as? String,
              let command = json["command"] as? String, !command.isEmpty,
              let pid = (json["pid"] as? NSNumber)?.int32Value, let ts = (json["ts"] as? NSNumber)?.doubleValue
        else { return nil }
        self.id = id
        self.session = session
        self.pid = pid
        self.command = command
        self.ts = ts
    }

    static func isID(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Whether a click counts, both times in seconds of one clock. The buttons move when a row above
    /// them comes or goes, and a click already on its way to something else would land on Allow.
    static func takesClick(at now: Double, movedAt: Double) -> Bool { now - movedAt >= 0.7 }

    /// The ask a row draws. The newest one: Claude Code leaves the hook of a prompt answered in the
    /// terminal waiting, and its question is over.
    static func shown(in asks: [PermissionAsk], provider: String, session: String, state: String) -> PermissionAsk? {
        guard provider == Provider.claude.id, state == "permission" else { return nil }
        return asks.filter { $0.session == session }.max { $0.ts < $1.ts }
    }
}
