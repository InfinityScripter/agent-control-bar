import Foundation
import SQLite3

/// A read-only view of the local T3 server's current runs of the session-only agents. Its
/// projection is private to T3: a missing server or unsupported schema must never turn old
/// history into a live session.
struct T3RunSnapshot {
    var sessions: [String: Session] = [:]
    var nativeIDs: [String: String] = [:]
    var links: [String: URL] = [:]

    enum ReadError: Error { case unavailable }

    /// T3's driver names this app can show. They are the providers' own ids, so a row's provider is
    /// its driver and its key cannot collide with the other agent's run of the same thread.
    static let drivers: Set<String> = [Provider.cursor.id, Provider.antigravity.id]

    /// `drivers` are the ones the user switched on; the others are not read at all.
    static func read(home: URL, drivers: Set<String>) -> Self {
        var result = Self()
        for directory in ["userdata", "dev"] {
            // These are independent servers. A busy or incompatible database cannot confirm
            // any live rows, but must not hide the other server or preserve an old snapshot.
            guard let source = try? read(directory: home.appendingPathComponent(directory),
                                         development: directory == "dev", drivers: drivers) else { continue }
            result.sessions.merge(source.sessions) { first, _ in first }
            result.nativeIDs.merge(source.nativeIDs) { first, _ in first }
            result.links.merge(source.links) { first, _ in first }
        }
        return result
    }

    /// The rows of the drivers still switched on. A read started before a switch went off would
    /// otherwise bring that agent's rows back until the next one.
    func restricted(to drivers: Set<String>) -> Self {
        var kept = Self()
        for (key, session) in sessions where drivers.contains(session.provider) {
            kept.sessions[key] = session
            kept.nativeIDs[key] = nativeIDs[key]
            kept.links[key] = links[key]
        }
        return kept
    }

    private struct Runtime: Decodable {
        let pid: Int32
        let startedAt: String?

        var isLive: Bool {
            guard pid > 1, kill(pid, 0) == 0 || errno == EPERM else { return false }
            // After a crash this file may remain until another process inherits the old PID.
            var owner = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &owner, size) == size else { return true }
            guard owner.pbi_uid == getuid(), owner.pbi_status != SZOMB else { return false }
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let startedAt, let stamp = format.date(from: startedAt) else { return true }
            return Double(owner.pbi_start_tvsec) <= stamp.timeIntervalSince1970 + 1
        }
    }

    static func read(directory: URL, development: Bool, drivers: Set<String>) throws -> Self {
        // Spelled into the SQL rather than bound: only names from the fixed list above get here.
        let names = Self.drivers.intersection(drivers).sorted()
        let driverList = names.map { "'" + $0 + "'" }.joined(separator: ",")
        guard !names.isEmpty,
              let data = try? Data(contentsOf: directory.appendingPathComponent("server-runtime.json")),
              let runtime = try? JSONDecoder().decode(Runtime.self, from: data), runtime.isLive,
              let env = try? String(contentsOf: directory.appendingPathComponent("environment-id"), encoding: .utf8),
              let environment = SessionFormat.urlPathComponent(env.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return Self() }

        var db: OpaquePointer?
        let path = directory.appendingPathComponent("statev2.sqlite").path
        let opened = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { throw ReadError.unavailable }
        sqlite3_busy_timeout(db, 200)
        // The outer status list matches T3's partial recovery index. The latest executed run
        // wins even when it completed or changed providers. A future queued turn can coexist
        // with real work. A cancelled turn which never started did not replace it. The request's
        // node ties it to this particular run; a pending message question does not block work.
        let query = """
            SELECT t.thread_id, r.run_id,
              COALESCE(json_extract(t.payload_json, '$.worktreePath'), p.workspace_root, ''),
              json_extract(t.payload_json, '$.branch'),
              json_extract(r.payload_json, '$.modelSelection.model'),
              json_extract(pt.payload_json, '$.nativeThreadRef.nativeId'),
              unixepoch(COALESCE(json_extract(r.payload_json, '$.startedAt'), r.requested_at)),
              unixepoch(t.updated_at), r.status,
              EXISTS(SELECT 1 FROM orchestration_v2_projection_runtime_requests q
                     JOIN orchestration_v2_projection_nodes n ON n.node_id = q.node_id
                     WHERE q.thread_id = t.thread_id AND n.run_id = r.run_id AND q.status = 'pending'
                       AND q.resolved_at IS NULL
                       AND COALESCE(json_extract(q.payload_json, '$.responseCapability.type'), '') <> 'message'),
              pt.driver
            FROM orchestration_v2_projection_runs r
            JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
            JOIN orchestration_v2_projection_provider_threads pt ON pt.provider_thread_id = r.provider_thread_id
            JOIN projection_projects p ON p.project_id = t.project_id
            WHERE pt.driver IN (\(driverList)) AND t.archived_at IS NULL AND t.deleted_at IS NULL
              AND p.deleted_at IS NULL AND p.archived_at IS NULL AND r.completed_at IS NULL
              AND r.status IN ('queued','preparing','starting','running','waiting') AND r.status <> 'queued'
              AND NOT EXISTS (SELECT 1 FROM orchestration_v2_projection_runs next
                              WHERE next.thread_id = t.thread_id AND next.ordinal > r.ordinal
                                AND next.status NOT IN ('queued','rolled_back')
                                AND NOT (next.status = 'cancelled' AND json_extract(next.payload_json, '$.startedAt') IS NULL))
            """
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, query, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else { throw ReadError.unavailable }
        func string(_ i: Int32) -> String {
            sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
        }
        var snapshot = Self()
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            let thread = string(0)
            let cwd = string(2)
            let state = sqlite3_column_int(statement, 9) != 0 ? "permission" : (string(8) == "waiting" ? "idle" : "thinking")
            var session = Session(json: [
                "provider": string(10), "entrypoint": "t3-code", "surface": "t3", "t3_thread": thread,
                "cwd": cwd, "project": (cwd as NSString).lastPathComponent, "model": string(4),
                "started": true, "startedAt": sqlite3_column_double(statement, 6),
                "ts": sqlite3_column_double(statement, 7), "state": state,
            ], id: "t3:" + thread)
            session.branch = string(3)
            session.version = [environment, string(1), string(7), state].joined(separator: "|")
            snapshot.sessions[session.key] = session
            snapshot.nativeIDs[session.key] = string(5)
            if let component = SessionFormat.urlPathComponent(thread) {
                let scheme = development ? "t3code-dev" : "t3code"
                snapshot.links[session.key] = URL(string: "\(scheme)://threads/\(environment)/\(component)")
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw ReadError.unavailable }
        return snapshot
    }
}
