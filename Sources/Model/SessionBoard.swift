import Foundation

/// Every live session, and everything decided about them tick by tick: which files to read, which
/// sessions are dead, when a finished turn chimes, when a permission prompt asks for the user, how
/// same-named projects are told apart and which session leads the menu bar.
///
/// The disk, the clock, the process table and the frontmost app come in from outside; the
/// decisions come back out, and the caller does the deleting and the playing. That is what lets
/// the model check cover the loop around SessionEngine, which is where the bugs used to be.
final class SessionBoard {
    /// A state file as found on disk this pass.
    struct File {
        let key: String
        let path: String
        let provider: String
        let id: String
        let mtime: Date
    }

    /// The settings a tick reads, passed in so the board holds no copy that could go stale.
    struct Rules {
        /// The minimum turn length, in seconds, that chimes on completion; 0 is off.
        var soundThreshold: Double
        /// How long an idle session without a pid is kept; 0 keeps it forever.
        var stalePruneAge: Double
        var thinkingWords: [String]
        /// Whether a confirmed request for the user cues anything, a sound or a banner.
        var needsYou: Bool
        /// The agents allowed to lead the menu bar; nil is every agent. A session of an agent left
        /// out still lives, is reaped and is counted — it just never speaks for the icon.
        var leads: Set<String>? = nil
        /// The agents whose finished turns chime and whose requests cue a sound; nil is every
        /// agent. Separate from `leads`: hiding the menu bar status is not asking for silence
        /// about the sessions the panel still lists.
        var cues: Set<String>? = nil
        var hiddenModelServices: Set<ModelService> = []
    }

    struct Tick {
        /// Sessions whose owner has exited. Their current versions are ignored until a new hook;
        /// the app never unlinks a file that a concurrent hook may have just replaced.
        var reaped: [Session] = []
        var reapError: Error?
        /// A turn longer than the threshold has just finished.
        var chime = false
        /// The keys of the sessions that have just started waiting for the user while their
        /// terminal is not in front.
        var asking: [String] = []
        var needsYou: Bool { !asking.isEmpty }
        /// The single most important session: permission > working > the rest, most recent first.
        var lead: Session?
    }

    let engine: SessionEngine
    /// Whether the app with this bundle id is a T3 Code build. Builds have ids of their own.
    private let isT3App: (String) -> Bool
    private(set) var sessions: [String: Session] = [:]
    /// Keyed like `sessions`, "<provider>:<id>". Cleared together in `forget(_:)` and nowhere
    /// else, so a session cannot leave one of them behind.
    private var mtimes: [String: Date] = [:]
    private var reapedMtimes: [String: Date] = [:]
    private var mirroredHooks: [String: Session] = [:]
    private var retryReapAt: Double = 0
    private(set) var dismissals: [String: String]
    private var prevState: [String: String] = [:]
    private var words: [String: String] = [:]
    private var turnStart: [String: Double] = [:]

    init(engine: SessionEngine, dismissals: [String: String] = [:],
         isT3App: @escaping (String) -> Bool = { _ in false }) {
        self.engine = engine
        self.isT3App = isT3App
        self.dismissals = dismissals
    }

    /// Persist first: a failed write leaves the row and its attention state intact. A stale
    /// click carries the old version, so it cannot dismiss a newer event under the same id.
    @discardableResult
    func dismiss(key: String, version: String, persist: ([String: String]) throws -> Void) throws -> Bool {
        guard !version.isEmpty, sessions[key]?.version == version else { return false }
        var next = dismissals
        next[key] = version
        try persist(next)
        dismissals = next
        // The persistence seam may deliver a newer hook before it returns.
        guard sessions[key]?.version == version else { return false }
        reapedMtimes[key] = mtimes[key]
        forget(key)
        nameClones()
        return true
    }

    /// How many unsuppressed files are on disk — also counts a file whose JSON did not parse.
    var fileCount: Int { mtimes.count }

    /// The thinking word picked for this session's current turn, if it is thinking.
    func word(for key: String) -> String? { words[key] }

    /// Re-read the files whose mtime changed and drop the sessions whose file is gone. Writes are
    /// atomic renames, so a content update bumps the mtime and is never read torn. `branch` is
    /// asked only on a changed file — a hook event — never on a bare tick.
    func reload(_ files: [File], read: (String) -> [String: Any]?, branch: (String) -> String) {
        let present = Set(files.map(\.key))
        for key in Array(mtimes.keys) where !present.contains(key) { forget(key) }
        reapedMtimes = reapedMtimes.filter { present.contains($0.key) }
        for f in files {
            if reapedMtimes[f.key] == f.mtime { continue }
            reapedMtimes[f.key] = nil
            if mtimes[f.key] == f.mtime { continue }
            mtimes[f.key] = f.mtime
            guard let json = read(f.path) else { continue }
            var s = Session(json: json, id: f.id)
            s.fileMtime = f.mtime
            s.version = Session.version(json: json, mtime: f.mtime)
            if dismissals[f.key] == s.version {
                reapedMtimes[f.key] = f.mtime
                forget(f.key)
                continue
            }
            mirroredHooks[f.key] = nil
            s.eff = sessions[f.key]?.eff ?? ""
            s.asyncQuestion = sessions[f.key]?.asyncQuestion ?? false
            s.waitingSince = sessions[f.key]?.waitingSince ?? 0
            // The directory a file was found in settles the provider, whatever the file says: a
            // hand-edited or truncated `provider` must not send the reap at another agent's
            // directory, and a file in codex/state.d is a Codex session by construction.
            s.provider = f.provider
            if Provider.isOther(s.provider) { s.cutText() }
            s.branch = branch(s.cwd)
            sessions[f.key] = s
        }
    }

    /// These rows live as long as their host reports them; they have no hook file or process of their own.
    func reloadExternal(_ snapshot: [String: Session], nativeIDs: [String: String] = [:]) {
        // Both sets carry the agent: one snapshot holds Cursor and Antigravity runs, and a hook row
        // of one agent must not stand down for the other agent's run of a matching id or thread.
        let conversations = Set(snapshot.compactMap { key, s in
            nativeIDs[key].flatMap { $0.isEmpty ? nil : s.provider + ":" + $0 }
        })
        let threads = Set(snapshot.values.compactMap { $0.t3Thread.isEmpty ? nil : $0.provider + ":" + $0.t3Thread })
        func mirrored(_ s: Session) -> Bool {
            guard !s.isT3Run else { return false }
            if conversations.contains(s.key) { return true }
            // A terminal or editor started from T3 inherits its thread id too.
            return s.termProgram.isEmpty && s.tty.isEmpty && s.surface.isEmpty
                && threads.contains(s.provider + ":" + s.t3Thread) && isT3App(s.termBundle)
        }
        for (key, session) in mirroredHooks where !mirrored(session) {
            sessions[key] = session
            mirroredHooks[key] = nil
        }
        for (key, session) in sessions where mirrored(session) {
            mirroredHooks[key] = session
            sessions[key] = nil
            prevState[key] = nil
            turnStart[key] = nil
        }
        // By key, which carries the agent, so one agent's runs never count as the other's.
        for (key, session) in sessions where session.isT3Run && snapshot[key] == nil { forget(key) }
        for (key, var session) in snapshot {
            guard dismissals[key] != session.version, sessions[key]?.version != session.version else { continue }
            session.eff = sessions[key]?.eff ?? ""
            session.waitingSince = sessions[key]?.waitingSince ?? 0
            sessions[key] = session
        }
    }

    /// The app a row's session file recorded. A T3 run has no file of its own, so this asks the
    /// hook rows it replaced; "" when none of them named a T3 Code build.
    func recordedBundle(of session: Session) -> String {
        guard session.isT3Run else { return session.termBundle }
        return mirroredHooks.values.first {
            $0.provider == session.provider && $0.t3Thread == session.t3Thread && isT3App($0.termBundle)
        }?.termBundle ?? ""
    }

    /// Branches otherwise refresh only on hook events; the panel asks again when it opens, to
    /// catch a checkout made while a session sat idle.
    func refreshBranches(_ branch: (String) -> String) {
        for (key, s) in sessions where !s.cwd.isEmpty { sessions[key]?.branch = branch(s.cwd) }
    }

    func tick(now: Double, rules: Rules, pidAlive: (Int32) -> Bool,
              frontmost: () -> String?, frontmostHosts: (Session) -> Bool = { _ in false },
              owner: (Session) -> RunningProcesses.Presence = { _ in .unknown },
              persistReaped: ([String: String]) throws -> Void = { _ in }) -> Tick {
        var out = Tick()
        for key in sessions.keys.sorted() {
            guard var s = sessions[key] else { continue }
            let previousEffective = s.eff
            s.eff = engine.effectiveState(s, now: now)   // once per tick; the menu and tooltip reuse it
            s.asyncQuestion = engine.asyncQuestion(s)
            // From this tick, not from the file: Codex writes nothing when it asks. The first look
            // after a launch has only the last event's time to go by.
            if SessionActivityGroup(state: s.eff, asyncQuestion: s.asyncQuestion) != .needsYou {
                s.waitingSince = 0
            } else if s.waitingSince == 0 {
                s.waitingSince = previousEffective.isEmpty ? s.ts : now
            }
            // Reap on PROCESS death, not idle time: a session leaves only when its process is gone
            // (closed or crashed terminal, quit app), so an idle-but-open session stays and the
            // icon holds. Pre-upgrade files have no pid (0) — fall back to the idle+age prune so
            // they cannot linger forever. Codex CLI owners override the shared daemon PID when the probe has an answer.
            let codexTerminal = s.provider == "codex" && s.surface == "cli" && !s.tty.isEmpty
            let ownership = s.ownedByCursorEditor || codexTerminal ? owner(s) : .unknown
            let dead = ownership == .dead || (ownership != .alive && (s.pid > 0 ? !pidAlive(s.pid)
                                 : (s.eff == "idle" && rules.stalePruneAge > 0
                                    && now - s.ts > rules.stalePruneAge)))
            if dead && !s.isT3Run {
                out.reaped.append(s)
                sessions[key] = s
                continue
            }
            sessions[key] = s
            pickWord(s, from: rules.thinkingWords)
            // The edge is tracked for every session, so switching an agent back on cannot fire a
            // chime for a turn that ended while it was out of sight.
            let cues = (rules.cues?.contains(s.provider) ?? true)
                && !rules.hiddenModelServices.contains(s.modelService)
            if completionEdge(s, now: now, threshold: rules.soundThreshold), cues { out.chime = true }
            // The frontmost-app lookup is a workspace query and the ancestor one a walk up the
            // process table, so both run only on a confirmed edge.
            if rules.needsYou, cues, s.eff == "permission", previousEffective != "permission",
               NeedsYouSound.shouldCue(prevState: previousEffective, effective: s.eff,
                                       hostBundle: s.termBundle, frontmost: frontmost(),
                                       frontmostHosts: frontmostHosts(s),
                                       tabsInHost: liveTabs(of: s.termBundle, pidAlive: pidAlive)) {
                out.asking.append(key)
            }
            prevState[key] = s.state
        }
        if !out.reaped.isEmpty {
            let closed = out.reaped
            out.reaped = []
            // One durable batch per cleanup, never an unlink. A write failure leaves the rows
            // visible and retries after five seconds rather than writing on every render tick.
            if now >= retryReapAt {
                var next = dismissals
                for session in closed { next[session.key] = session.version }
                do {
                    try persistReaped(next)
                    dismissals = next
                    retryReapAt = 0
                    for session in closed where sessions[session.key]?.version == session.version {
                        reapedMtimes[session.key] = mtimes[session.key]
                        forget(session.key)
                        out.reaped.append(session)
                    }
                } catch {
                    out.reapError = error
                    retryReapAt = now + 5
                }
            }
        }
        nameClones()
        out.lead = lead(for: rules.leads, hiding: rules.hiddenModelServices)
        return out
    }

    /// Terminals of one app that hold a live agent. By tty, so a helper agent started by the one
    /// in a tab does not make it two.
    private func liveTabs(of bundle: String, pidAlive: (Int32) -> Bool) -> Int {
        Set(sessions.values.filter {
            $0.termBundle == bundle && !$0.tty.isEmpty && $0.pid > 0 && pidAlive($0.pid)
        }.map(\.tty)).count
    }

    func lead(for providers: Set<String>? = nil, hiding hiddenServices: Set<ModelService> = []) -> Session? {
        sessions.values.filter {
            (providers?.contains($0.provider) ?? true) && !hiddenServices.contains($0.modelService)
        }.max { a, b in
            let pa = Self.priority(of: a.eff), pb = Self.priority(of: b.eff)
            return pa == pb ? a.ts < b.ts : pa < pb
        }
    }

    /// Rank an EFFECTIVE state for surfacing, so a session awaiting permission is never hidden
    /// behind one merely thinking. `eff` only ever yields permission / thinking / tool / idle.
    static func priority(of eff: String) -> Int {
        eff == "permission" ? 2 : (isWorkingState(eff) ? 1 : 0)
    }

    private func forget(_ key: String) {
        if let gone = sessions[key], !gone.transcript.isEmpty {
            engine.dropCache(forTranscript: gone.transcript)
        }
        sessions[key] = nil
        mirroredHooks[key] = nil
        mtimes[key] = nil; prevState[key] = nil; words[key] = nil; turnStart[key] = nil
    }

    /// Re-pick a word each time a session ENTERS thinking (a prompt, or a tool -> thinking `post`),
    /// avoiding an immediate repeat, so a tool round-trip lands a different word. Held steady while
    /// the session stays thinking.
    private func pickWord(_ s: Session, from list: [String]) {
        guard s.state == "thinking", prevState[s.key] != "thinking" else { return }
        var w = list.randomElement() ?? "Thinking"
        if list.count > 1 { while w == words[s.key] { w = list.randomElement() ?? w } }
        words[s.key] = w
    }

    /// Working -> done edge, gated on the turn lasting at least `threshold` seconds (0 = off).
    /// Reads prevState, which the tick writes only after this runs.
    private func completionEdge(_ s: Session, now: Double, threshold: Double) -> Bool {
        if isWorkingState(s.state), s.startedAt > 0 { turnStart[s.key] = s.startedAt }
        let prev = prevState[s.key] ?? ""
        var edge = false
        if threshold > 0, s.state == "done", prev != "done", let start = turnStart[s.key], start > 0,
           s.provider != "codex" || s.eff != "permission",
           now - start >= threshold { edge = true }
        if s.state == "done" { turnStart[s.key] = 0 }
        return edge
    }

    /// Same-named projects (two clones or worktrees of one repo) get a folder qualifier —
    /// "work/myrepo" vs "tmp/myrepo" — so their rows stay tellable apart. Runs after the reap so
    /// dead sessions cannot force a qualifier onto a now-unique name. Only non-empty cwds count as
    /// locations: a file without one is location-unknown, and counting "" as a place forced a bogus
    /// qualifier onto a genuinely unique row.
    private func nameClones() {
        var cwdsByProject: [String: Set<String>] = [:]
        for s in sessions.values where !s.project.isEmpty && !s.cwd.isEmpty {
            cwdsByProject[s.project, default: []].insert(s.cwd)
        }
        // Once per project: asked for each row, fifty clones cost fifty times fifty paths a tick.
        let qualifiers = cwdsByProject.filter { $0.value.count > 1 }.mapValues(SessionBoard.cloneQualifiers)
        for (key, s) in sessions {
            let folder = qualifiers[s.project]?[s.cwd] ?? ""
            sessions[key]?.displayName = folder.isEmpty ? s.project : folder + "/" + s.project
        }
    }

    /// For each clone, the nearest folder above the project that is not the same for every one. The
    /// parent alone is not enough: two worktrees of one service end in the same
    /// `…/frontend/services/<name>`, so both rows read "services/<name>" and only got longer. A
    /// clone whose path runs out before that depth has no folder there and gets "".
    private static func cloneQualifiers(among cwds: Set<String>) -> [String: String] {
        let folders = Dictionary(uniqueKeysWithValues: cwds.map { cwd in
            (cwd, Array(cwd.split(separator: "/").dropLast().reversed()))
        })
        let deepest = folders.values.map(\.count).max() ?? 0
        let differing = (0..<deepest).first { depth in
            Set(folders.values.map { depth < $0.count ? $0[depth] : "" }).count > 1
        }
        // Paths that differ only in spelling ("/a/repo" and "/a/repo/") have no differing folder.
        return folders.mapValues { own in
            let depth = differing ?? 0
            return depth < own.count ? String(own[depth]) : ""
        }
    }
}

extension Provider {
    /// Any program can fill another agent's folder, so only its newest files are read.
    static func newest(_ files: [SessionBoard.File]) -> [SessionBoard.File] {
        guard files.contains(where: { isOther($0.provider) }) else { return files }
        var count: [String: Int] = [:]
        return files.sorted { $0.mtime > $1.mtime }.filter { file in
            guard isOther(file.provider) else { return true }
            count[file.provider, default: 0] += 1
            return count[file.provider, default: 0] <= 100
        }
    }
}
