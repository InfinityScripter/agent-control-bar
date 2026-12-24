/// Which sessions the panel lists, and the two notices that depend on that answer.
///
/// These rules were in the menu builder and then in the controller's panel code, and every one of
/// them is the fix for a reported bug. They are here so the model check can hold them: the
/// controller hands over what it knows and turns the keys that come back into rows.
enum SessionRows {
    /// The keys of the sessions a user should see, in the order they should see them.
    /// Each session carries its effective state in `eff` already.
    static func visible(_ sessions: [Session], now: Double, agents: AgentDisplay,
                        stalePruneAge: Double) -> [String] {
        // Gate ONLY the desktop app: opening a conversation there seeds an idle session without
        // real activity, so a desktop session stays out until a prompt or tool fires. CLI, terminal
        // and editor sessions are launched deliberately and surface the moment they start.
        // Filter by the session's subscription before choosing a fallback row below.
        let ordered = sessions.sorted {
            $0.ts == $1.ts ? $0.key < $1.key : $0.ts > $1.ts
        }.filter { s in
            guard !agents.hiddenServices.contains(s.modelService) else { return false }
            let gated = s.entrypoint == "claude-desktop"
            return !gated || s.started || isActiveState(s.eff)
        }
        // Hiding is render-only — the file, and thus liveness, is untouched. The most recent
        // session is always kept, so the panel never goes empty while one is alive.
        var visible = ordered.filter { s in
            let resting = SessionActivityGroup(state: s.eff, asyncQuestion: s.asyncQuestion) == .idle
            return !(stalePruneAge > 0 && resting && now - s.ts > stalePruneAge)
        }
        if visible.isEmpty, let lead = ordered.first { visible = [lead] }
        return visible.sorted { place($0) < place($1) }.map(\.key)
    }

    /// How many resting sessions `visible` leaves out for their age alone.
    static func hiddenIdle(_ sessions: [Session], now: Double, agents: AgentDisplay,
                           stalePruneAge: Double) -> Int {
        visible(sessions, now: now, agents: agents, stalePruneAge: 0).count
            - visible(sessions, now: now, agents: agents, stalePruneAge: stalePruneAge).count
    }

    /// Needs you runs from the longest wait and Working from the oldest turn, so a tool call does
    /// not move a row. Idle runs newest first.
    private static func place(_ s: Session) -> (Int, Double, String) {
        switch SessionActivityGroup(state: s.eff, asyncQuestion: s.asyncQuestion) {
        case .needsYou: return (0, s.waitingSince > 0 ? s.waitingSince : s.ts, s.key)
        case .working: return (1, s.startedAt > 0 ? s.startedAt : s.ts, s.key)
        case .idle: return (2, -s.ts, s.key)
        }
    }

    /// "Open Claude" stands in for an empty list, and only where it can lead somewhere: the
    /// desktop app is running and the panel is one that shows Claude at all.
    static func offersOpenClaude(rows: Int, desktopRunning: Bool, agents: AgentDisplay) -> Bool {
        rows == 0 && desktopRunning && agents.inPanel(Provider.claude.id)
    }

    /// Whether to say that Codex's sessions are missing because its hooks are not approved.
    ///
    /// Asked of every session this app knows about, not of the rows above: a Codex session that
    /// has simply been resting longer than the hide-idle age is missing from the list too, and
    /// saying "hidden — approve its hooks" about THAT one names the wrong cause entirely. Once
    /// Codex writes down a session at all, its hooks are running, whatever else is unapproved.
    static func codexHooksBlocked(untrusted: Int, agents: AgentDisplay, sessions: [Session]) -> Bool {
        untrusted > 0 && agents.inPanel(Provider.codex.id)
            && !sessions.contains { $0.provider == Provider.codex.id }
    }
}
