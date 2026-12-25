import Foundation
import CryptoKit

// The per-session state model, separated from the UI so the model checks can hold it: every
// serious bug of the 0.7.x review lived in logic main.swift kept untestable. Sources/main.swift
// draws; this file decides. The state files parsed here are written by hooks/update.js and
// hooks/lifecycle.js — their key inventory is pinned by tests/merge.test.js and by the seam
// fixture the node suite writes for the model checks.

struct Session {
    static let asyncQuestionHint: String = "Codex asked an optional question in this turn. It can keep working without an answer. "
        + "Closing or skipping the card happens in Codex only; the mark goes away once you answer or the turn ends."

    var id: String, state: String, label: String, project: String, transcript: String
    var cwd: String         // session working directory; "" on pre-upgrade files
    var entrypoint: String  // CLAUDE_CODE_ENTRYPOINT: "cli", "claude-desktop", …
    var termProgram: String // TERM_PROGRAM for CLI sessions: "Apple_Terminal", "iTerm.app", …
    var termBundle: String  // __CFBundleIdentifier of the hosting app; "" over ssh / pre-upgrade files
    var t3Thread: String    // T3CODE_THREAD_ID: the T3 Code thread hosting the session; "" outside T3 Code
    // The session's controlling terminal, "/dev/ttys004". Terminal and iTerm both hand a tab's tty
    // to AppleScript, so this is what turns "raise the terminal app" into "focus THAT tab". "" for
    // a session with no terminal at all — the desktop app, an IDE panel, a pre-upgrade file.
    var tty: String
    var pid: Int32          // the session's `claude` process; kill(pid,0) drives liveness. 0 = pre-upgrade file.
    var started: Bool       // true once the session had real activity (a prompt/tool); a merely-opened
                            // conversation seeds started=false and stays out of the dropdown.
    var startedAt: Double, ts: Double
    // How full this session's context window is, measured by hooks/update.js from the
    // transcript on every event. Claude Code hands this number to statusLine and to nothing
    // else, and the desktop app never runs statusLine — so it is recomputed rather than read.
    var pct: Int?
    var tokens: Int?
    var window: Int?
    var model: String = ""
    var assumed = false    // the window size is a family guess, not a known figure
    // Session totals Claude Code reports to statusLine only, captured by hooks/statusline.py
    // and carried into the state file by hooks/update.js. nil for a session no status line
    // ever ran for — the desktop app runs none — and the card leaves the block out.
    var cost: Double?      // USD so far, rounded to cents by the writer
    var duration: Int?     // seconds of wall time
    var linesAdded: Int?
    var linesRemoved: Int?
    var dirty: Int?        // files with uncommitted changes in cwd; nil outside a git repo

    // Which agent this session belongs to: "claude" or "codex". A string rather than an enum for
    // the same reason `state` is one — the value is produced by a hook in another language, and a
    // third agent must not require a synchronized Swift edit. A file without the field is
    // Claude's: it was written before Codex existed, and every pre-upgrade session has one.
    var provider: String = "claude"
    private let reportedModelService: String?
    var modelService: ModelService { ModelService(reported: reportedModelService, agent: provider) }
    /// Whether opening this Claude session can reach anything: the desktop app, its T3 Code
    /// thread, or the app hosting its terminal. A pre-upgrade CLI file records none of them, and
    /// a click on it would do nothing while looking like it worked.
    var hasFocusTarget: Bool {
        entrypoint == "claude-desktop" || !t3Thread.isEmpty || !termBundle.isEmpty || !termProgram.isEmpty
    }
    // Where a Codex session runs: "cli", "ide", "app", "exec", or "" when its rollout named an
    // originator we do not know. Claude's equivalent is inferred from entrypoint + TERM_PROGRAM
    // instead, because Claude Code does not state it.
    var surface: String = ""
    // The Codex turn this state was written during, from the `turn_id` its hook payload carries on
    // every turn-scoped event. The rollout stamps the same id on the record that ENDS the turn, so
    // the two can be matched exactly — see effectiveState's turn-over net. "" for Claude, which has
    // no such id, and for a Codex build that stamps none.
    var turnID: String = ""

    // The exact state-file version shown to the user; includes subsecond mtime so two
    // otherwise identical hook events in one second remain distinct across app restarts.
    var version: String = ""
    var fileMtime: Date = .distantPast

    static func version(json: [String: Any], mtime: Date) -> String {
        guard var data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        else { return "" }
        data.append(Data(String(mtime.timeIntervalSince1970).utf8))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    var eff: String = ""   // effective state, recomputed once per tick in evaluate()
    var asyncQuestion = false
    /// When the session entered "Needs you"; 0 while it is not there. SessionBoard keeps it, since a
    /// repeated request overwrites `ts`.
    var waitingSince: Double = 0
    var branch: String = ""      // git branch (or short SHA when detached); "" outside a repo
    var displayName: String = "" // project, parent-qualified when two live sessions share a name
    var title: String           // the chat's own name, as its agent records it; "" when it has none

    /// The project as a row and a banner call it.
    var projectName: String {
        if !displayName.isEmpty { return displayName }
        return project.isEmpty ? "session" : project
    }
    /// What a row and a banner lead with.
    var name: String { title.isEmpty ? projectName : title }

    static let cursorEditorBundleID = "com.todesktop.230313mzl4w4u92"
    var ownedByCursorEditor: Bool {
        provider == "cursor" && surface == "ide" && termBundle == Self.cursorEditorBundleID
    }

    /// A run T3 Code reports itself (T3RunSnapshot), as opposed to a hook file. The agent is checked
    /// too: only the snapshot writes surface "t3", but a hand-edited file of another agent must not
    /// become a row that no age cap or reap can end.
    var isT3Run: Bool { T3RunSnapshot.drivers.contains(provider) && entrypoint == "t3-code" && surface == "t3" }

    // The key this session is held under, and the reason it is not just the id: two agents
    // generate session ids independently, and one collision would make a Codex session's file
    // overwrite a Claude session's row — or be deleted from the wrong directory.
    var key: String { provider + ":" + id }

    init(json o: [String: Any], id: String) {
        self.id = id
        self.state = o["state"] as? String ?? "idle"
        self.label = o["label"] as? String ?? ""
        self.project = o["project"] as? String ?? ""
        self.title = o["title"] as? String ?? ""
        self.transcript = o["transcript"] as? String ?? ""
        self.cwd = o["cwd"] as? String ?? ""
        self.entrypoint = o["entrypoint"] as? String ?? ""
        self.termProgram = o["term_program"] as? String ?? ""
        self.termBundle = o["term_bundle"] as? String ?? ""
        self.t3Thread = o["t3_thread"] as? String ?? ""
        self.tty = o["tty"] as? String ?? ""
        self.pid = Int32(truncatingIfNeeded: (o["pid"] as? NSNumber)?.intValue ?? 0)
        self.started = o["started"] as? Bool ?? false
        self.startedAt = (o["startedAt"] as? NSNumber)?.doubleValue ?? 0
        self.ts = (o["ts"] as? NSNumber)?.doubleValue ?? 0
        self.pct = (o["pct"] as? NSNumber)?.intValue
        self.tokens = (o["tokens"] as? NSNumber)?.intValue
        self.window = (o["window"] as? NSNumber)?.intValue
        self.model = o["model"] as? String ?? ""
        self.assumed = o["assumed"] as? Bool ?? false
        self.cost = (o["cost"] as? NSNumber)?.doubleValue
        self.duration = (o["duration"] as? NSNumber)?.intValue
        self.linesAdded = (o["linesAdded"] as? NSNumber)?.intValue
        self.linesRemoved = (o["linesRemoved"] as? NSNumber)?.intValue
        self.dirty = (o["dirty"] as? NSNumber)?.intValue
        self.provider = o["provider"] as? String ?? "claude"
        self.reportedModelService = o["modelService"] as? String
        self.surface = o["surface"] as? String ?? ""
        self.turnID = o["turn_id"] as? String ?? ""
    }

    /// Any program can write another agent's file, so its text is cut on the way in, by the same
    /// code points and lengths as the hooks cut it.
    mutating func cutText() {
        func cut(_ text: String, _ length: Int) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.prefix(length)))
        }
        label = cut(label, 80)
        project = cut(project, 80)
        title = cut(title, 80)
        model = cut(model, 80)
        cwd = cut(cwd, 1024)
    }
}

/// What a session's transcript says about the turn its state file was written during.
///
/// File-derived only: every comparison against the session itself happens outside, which is what
/// lets one cache entry per transcript stay correct no matter which session reads it.
struct TurnFacts {
    /// Claude Code's "[Request interrupted by user]" marker — the only thing that says a turn is
    /// over there, since neither Esc nor a denied permission fires a hook. Always false for Codex:
    /// it has an Interrupt hook, and states the abort in the rollout besides.
    var interrupted = false
    /// Unix time of the last turn record — Claude's permission net runs off this clock.
    var turnTs: Double?
    /// The current Codex turn's completion, preserved when another turn finishes late.
    var turnOver: CodexRollout.Boundary?
    var turnStart: CodexRollout.Boundary?
    var inputPending = false
    /// The file's own mtime, from the same stat the fields above are cached against.
    var mtime: Date = .distantPast
}

/// The state machine behind every session row and the menu bar icon.
final class SessionEngine {
    var codexAttention: CodexAttention?
    private static let turnTypes = ["\"type\":\"user\"", "\"type\":\"assistant\""].map { Data($0.utf8) }
    // private so the compiler guards the seam: dropCache is the one sanctioned door in.
    private var turnLineCache: [String: (size: UInt64, mtime: Date, facts: TurnFacts)] = [:]
    private var questionCache: [String: CodexRollout.Questions] = [:]

    /// A dead session's transcript leaves the cache with it — keyed by path, not id.
    func dropCache(forTranscript path: String) {
        turnLineCache[path] = nil
        questionCache[path] = nil
    }

    /// Read after effectiveState refreshes the shared parser, without a second file read per tick.
    func asyncQuestion(_ s: Session) -> Bool {
        s.provider == "codex"
            && (questionCache[s.transcript]?.hasAsyncQuestion(turn: s.turnID, at: s.ts) ?? false)
    }

    /// A T3 poll can change a row between ticks. Show its new state immediately, but leave
    /// the previous tick's value in eff so the next tick can still detect a new question.
    func displayState(_ s: Session, now: Double) -> String {
        s.isT3Run || s.eff.isEmpty ? effectiveState(s, now: now) : s.eff
    }

    // Per-session effective state with two recovery nets: an absolute age cap, plus the transcript
    // "interrupted by user" marker (Esc / denied permission fire no hook, freezing the file). "done"
    // collapses to rest.
    func effectiveState(_ s: Session, now: Double) -> String {
        // T3 reports the current state on every snapshot, even during long, silent turns.
        if s.isT3Run { return s.state == "done" ? "idle" : s.state }
        let facts: TurnFacts?
        if !s.transcript.isEmpty, s.provider == "codex" || (s.provider == "claude" && isActiveState(s.state)) {
            facts = turnFacts(ofFileAt: s.transcript, provider: s.provider)
        } else { facts = nil }
        if s.provider == "codex" {
            if facts?.inputPending == true { return "permission" }
            if let over = facts?.turnOver, over.failed, endsThisTurn(over, s) { return "permission" }
            if let approval = codexAttention?.approval(for: s, now: now),
               facts?.turnOver.map({ endsThisTurn($0, s) }) != true {
                let newerStart = facts?.turnStart.map {
                    $0.at > approval.observedAt || (!$0.turn.isEmpty && $0.turn != approval.turn)
                } ?? false
                if !newerStart { return "permission" }
            }
            // Codex fires PermissionRequest before deciding whether auto-review handles it.
            if s.state == "permission" { return "idle" }
        }
        if isActiveState(s.state) {
            // The ts is stamped by the last hook event and untouched while a tool runs — there
            // is no "still running" hook — so every cap here is a last resort, not a measurement.
            // tool gets an hour: builds and test suites legitimately run for tens of minutes,
            // and the old flat 15 read them as idle while the stale-prune (same clock) hid the
            // row mid-build. A genuinely dead one is caught far earlier by the interrupt net or
            // the pid reap. 30 minutes for permission, not the 2 hours it once was: with the
            // transcript nets below this is a last resort, and a frozen amber dot outranks
            // every live session.
            let cap: Double = s.state == "permission" ? 1800 : (s.state == "tool" ? 3600 : 900)
            if now - s.ts > cap {
                // A streaming transcript is proof of life past the cap for a THINKING session:
                // records append every ~1.7s median while the model streams, so a fresh mtime
                // means work, not a wedge. Extension only — never demotion — so it cannot
                // collide with the v0.5.6 decision against turn-record-based demotion. Tool
                // states get no such net on purpose: the transcript is silent by design while
                // a tool runs (its record lands at completion), which is why their cap is an
                // hour instead. The mtime comes from the turnFacts stat above — this path used
                // to stat the same file a second time for the same answer.
                var streaming = false
                if s.state == "thinking", let mtime = facts?.mtime {
                    streaming = now - mtime.timeIntervalSince1970 <= 120
                }
                if !streaming { return "idle" }
            }
            if let facts {
                if facts.interrupted { return "idle" }
                // Codex states the end of a turn in the rollout itself, and that outranks whatever
                // the last hook claimed was running: the turn is over even if Stop never arrived.
                // It often does not — a hook Codex has not been trusted with is skipped silently,
                // SessionEnd and Interrupt are killed after a second, and a turn that ends in an
                // abort or an error need not pass through Stop at all. Without this net the row
                // kept its spinner, its live timer and its share of the menu bar animation until
                // the flat cap above expired, fifteen minutes later.
                if let over = facts.turnOver, endsThisTurn(over, s) { return "idle" }
                // While a permission prompt waits, the transcript is silent — the tool_use that
                // opened it is already on disk. So a turn record younger than the prompt means
                // the prompt was answered, whatever form the answer took: deny and Esc write
                // one without firing any hook. +2s keeps that same tool_use record, stamped in
                // the prompt's own second, from ending the wait it started. Permission only:
                // thinking/tool sessions append turn records as part of normal work (measured
                // median gap 1.7s), so the same test there would idle a session mid-stride.
                if s.state == "permission", let t = facts.turnTs, t > s.ts + 2 { return "idle" }
            }
            return s.state
        }
        return s.state == "done" ? "idle" : s.state
    }

    /// Whether a finished-turn record in the rollout is the turn this session's state file was
    /// written during — the question "is the row still working?" reduces to.
    ///
    /// By id when both sides carry one, which is exact and immune to the single race a clock
    /// comparison has: a prompt sent inside the same wall-clock second the previous turn finished
    /// in. The hook stamps whole seconds and the rollout stamps milliseconds, so that second cannot
    /// be told apart by time alone.
    ///
    /// The clock is the fallback for a build that stamps no turn id, and it deliberately takes no
    /// safety margin. A margin here does not degrade gracefully: the boundary record and the
    /// session's `ts` both stop moving once the turn ends, so a comparison that fails once fails
    /// for good, and the row sits spinning for the whole cap — which is the exact failure this net
    /// exists to end. The race it trades against costs a sub-second flicker that the next rollout
    /// append corrects.
    private func endsThisTurn(_ over: CodexRollout.Boundary, _ s: Session) -> Bool {
        if !s.turnID.isEmpty, !over.turn.isEmpty { return over.turn == s.turnID }
        return over.at > s.ts
    }

    // What the transcript says about the session, read once per file change and cached — a sampling
    // pass once put the raw per-tick read among the timer's top costs, and re-parsing an unchanged
    // file every tick is the same class of waste. One stat() per tick otherwise, which is also what
    // carries the mtime the streaming-proof above rides on.
    //
    // Two parsers behind one call, because the two agents write nothing in common. Claude Code's
    // turn records have to be mined for an interrupt marker and a timestamp; Codex's rollout states
    // its turn boundaries outright (CodexRollout). Reading a rollout with Claude's parser is what
    // this used to do, and it found nothing at all — see the header of CodexRollout.swift.
    private func turnFacts(ofFileAt path: String, provider: String) -> TurnFacts {
        if provider == "codex" {
            var questions = questionCache[path] ?? CodexRollout.Questions()
            let pending = questions.pending(in: path)
            questionCache[path] = questions
            return TurnFacts(turnOver: questions.turnOver, turnStart: questions.turnStart,
                             inputPending: pending, mtime: questions.mtime)
        }
        let stamp = FileStamp(path)
        let size = stamp?.size ?? 0
        let mtime = stamp?.modified ?? .distantPast
        if let hit = turnLineCache[path], hit.size == size, hit.mtime == mtime {
            var facts = hit.facts
            facts.mtime = mtime
            return facts
        }
        var facts = TurnFacts(mtime: mtime)
        let line = scanTail(ofFileAt: path) { line -> String? in
            Self.turnTypes.contains(where: { line.range(of: $0) != nil })
                ? String(decoding: line, as: UTF8.self) : nil
        }
        facts.interrupted = line.map(Transcript.wasInterrupted) ?? false
        facts.turnTs = line.flatMap(Transcript.turnTimestamp)
        // A record that parses as a turn but carries no usable timestamp is format drift — the
        // permission net dies silently without it. Once per file change, not per tick, so
        // Console gets a trace instead of "sessions sometimes sit amber for the whole cap".
        if let line, facts.turnTs == nil, Transcript.isTurnRecord(line) {
            NSLog("ClaudeControlBar: turn record without a parseable timestamp — transcript format drift? \(path)")
        }
        turnLineCache[path] = (size, mtime, facts)
        return facts
    }

    /// Walk a file's tail newest-line-first, handing each line to `pick` until it answers.
    ///
    /// Escalating windows, 8 KB first: a streaming transcript invalidates the cache on every append,
    /// so the hot path must stay at the old price — the newest line there IS the record wanted. The
    /// larger reads pay only when the tail is all bookkeeping: Claude Code appends it after an
    /// interrupt in lines measured up to 112 KB, a Codex rollout's own records run larger still,
    /// and any fixed window is a bet against the next release's line — so the ladder ends at a hard
    /// ceiling instead. Split bytes, not Unicode Characters: streaming tool output made character
    /// splitting and substring searches dominate the polling timer's CPU.
    private func scanTail<T>(ofFileAt path: String, _ pick: (Data) -> T?) -> T? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        for chunk: UInt64 in [8_192, 262_144, 1_048_576] {
            try? fh.seek(toOffset: size > chunk ? size - chunk : 0)
            guard let data = try? fh.readToEnd() else { return nil }
            for line in data.split(separator: 10).reversed() {
                if let hit = pick(line) { return hit }
            }
            if size <= chunk { return nil }  // the whole file is read — there is nowhere left to look
        }
        return nil
    }
}

// The state vocabulary is strings written by the Node hooks (see code-conventions.md), so the
// two questions every layer asks of a state live here, once. Eleven hand-written copies of
// `== "thinking" || == "tool"` is how a fifth state would silently miss the icon or the menu.
/// A turn is in progress: the model is thinking or a tool is running.
func isWorkingState(_ state: String) -> Bool { state == "thinking" || state == "tool" }
/// The session needs the icon: working, or waiting for the user's permission.
func isActiveState(_ state: String) -> Bool { isWorkingState(state) || state == "permission" }
