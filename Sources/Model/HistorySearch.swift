import Foundation

/// Live and history share the same search rules. History also builds shell commands.
enum HistorySearch {
    /// Every word of the query has to appear in one of the fields; an empty query matches all.
    static func matches(_ query: String, in fields: [String]) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// An absolute path single-quoted for a shell, or nil for one that could break out of the
    /// line it is pasted into.
    static func shellPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
