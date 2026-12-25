import Foundation

/// The banner about a session that has just started waiting for the user: whether it gets one and
/// what it says. When it is due is up to NeedsYouSound.shouldCue, the same as for the sound.
struct NeedsYouBanner {
    let title: String
    let body: String

    /// nil for a session T3 Code hosts: T3 Code posts a banner of its own, and one request must
    /// not arrive twice.
    init?(_ s: Session) {
        guard s.entrypoint != "t3-code" else { return nil }
        title = "\(s.name) needs you"
        body = Provider.named(s.provider).title + " is waiting for you"
            + (s.title.isEmpty ? "" : " in \(s.projectName)")
            + (s.branch.isEmpty ? "" : " on \(s.branch)")
    }

    /// The notification is named after its session: a second request replaces the first banner,
    /// the answer takes it away, and a click finds the session again.
    private static let prefix = "needs-you:"
    static func id(for key: String) -> String { prefix + key }
    static func sessionKey(in id: String) -> String? {
        id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil
    }
}
