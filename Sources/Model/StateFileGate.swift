import Foundation

/// What one stat() says about a file. The per-tick gates below ask this 2.5 times a second for
/// every state file, and FileManager.attributesOfItem answers the same question with
/// getattrlist, two extended-attribute calls and a dictionary: measured at 40 µs a call against
/// 0.8 µs here, and at two thirds of everything tick() spent.
struct FileStamp {
    let modified: Date
    let size: UInt64
    let inode: UInt64

    init?(_ path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        // Counted from the reference date, the way Foundation does it, so this is the same Date
        // bit for bit. Counted from 1970 it comes out one ulp away for about half of all files,
        // and Session.version hashes the mtime: every session dismissed before the update would
        // have come back into the list.
        modified = Date(timeIntervalSinceReferenceDate:
            Double(st.st_mtimespec.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
                + Double(st.st_mtimespec.tv_nsec) / 1e9)
        size = UInt64(max(0, st.st_size))
        inode = UInt64(st.st_ino)
    }
}

/// What a look at one of the state files another process rewrites found. Three outcomes, because
/// the three mean three different things to a reader: no file at all is an answer (the figures
/// go, rather than standing until a restart), an unchanged mtime is a stat and no parse, and a
/// file that is there but unreadable is a half-written rewrite — for the few milliseconds that
/// lasts, the previous parse is the better of the two things to show, so it reads as unchanged
/// rather than as missing.
enum StateFileLook {
    case missing
    case unchanged
    case changed([String: Any])

    /// Read on a stat-per-tick gate: at 2.5 Hz for the app's whole life, against files another
    /// process rewrites every few minutes. Writes are atomic renames, so a changed mtime always
    /// means a whole new file. `gate` holds the mtime of the last successful parse.
    static func at(_ path: String, gate: inout Date?) -> StateFileLook {
        guard let stamp = FileStamp(path)?.modified else {
            gate = nil
            return .missing
        }
        if stamp == gate { return .unchanged }
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .unchanged }
        gate = stamp
        return .changed(object)
    }
}
