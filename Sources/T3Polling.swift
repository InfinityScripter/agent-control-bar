import Foundation

extension StatusController {
    /// The T3 drivers the user switched on. T3 names its drivers by the providers' own ids.
    var t3Drivers: Set<String> {
        var drivers: Set<String> = []
        if t3CursorEnabled { drivers.insert(Provider.cursor.id) }
        if t3AntigravityEnabled { drivers.insert(Provider.antigravity.id) }
        return drivers
    }

    /// One read for every enabled driver, so the board gets a single snapshot per poll and
    /// `reloadExternal` never forgets one agent's runs for the other's.
    func pollT3(now: Double, force: Bool = false) {
        let drivers = t3Drivers
        guard !drivers.isEmpty else {
            if force || t3PollID != nil || !t3Sessions.isEmpty {
                t3PollID = nil
                nextT3Poll = 0
                t3Snapshot = T3RunSnapshot()
                reloadSessions()
            }
            return
        }
        // One source switched off while the other stays on: its rows leave now rather than after
        // the next read, which a read already in flight would delay further.
        if t3Sessions.values.contains(where: { !drivers.contains($0.provider) }) {
            t3Snapshot = t3Snapshot.restricted(to: drivers)
            reloadSessions()
        }
        guard t3PollID == nil, force || now >= nextT3Poll else { return }
        nextT3Poll = now + 4
        let request = UUID()
        t3PollID = request
        let configuredHome = ProcessInfo.processInfo.environment["T3CODE_HOME"] ?? ""
        let home = URL(fileURLWithPath: configuredHome.isEmpty ? T3Sessions.defaultHome :
                           (configuredHome as NSString).expandingTildeInPath, isDirectory: true)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = T3RunSnapshot.read(home: home, drivers: drivers)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.t3PollID == request else { return }
                self.t3PollID = nil
                // A switch turned off while this read ran must not bring its agent's rows back.
                self.t3Snapshot = result.restricted(to: self.t3Drivers)
                // Option-click can arrive before the next tick. Its rows and links must agree.
                self.board.reloadExternal(self.t3Sessions, nativeIDs: self.t3NativeIDs)
            }
        }
    }
}
